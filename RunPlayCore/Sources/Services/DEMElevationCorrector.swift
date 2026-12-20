import Foundation

// MARK: - Tile source

/// Heights for one decoded DEM tile: `tileSize * tileSize` values in metres,
/// row-major from the tile's north-west pixel, at pixel centres. Non-finite
/// values read as unusable heights.
public struct DEMDecodedTile: Sendable {
    public let key: DEMTileKey
    public let heightsMeters: [Float]

    public init(key: DEMTileKey, heightsMeters: [Float]) {
        self.key = key
        self.heightsMeters = heightsMeters
    }
}

/// What a tile source produced for one request.
public struct DEMTileLoadResult: Sendable {
    /// Decoded tiles, each one of the requested keys.
    public var tiles: [DEMDecodedTile]
    /// Requested tiles whose file exists but could not be read or decoded.
    public var unreadableTiles: [DEMTileKey]

    public init(tiles: [DEMDecodedTile] = [], unreadableTiles: [DEMTileKey] = []) {
        self.tiles = tiles
        self.unreadableTiles = unreadableTiles
    }
}

/// A folder of DEM tiles at one zoom and tile size.
///
/// A correction asks once for exactly the tiles its route's samples read. A
/// requested tile the source does not have is left out of the result, and the
/// points it would cover keep their recorded altitude.
public protocol DEMTileSource: Sendable {
    var tileSet: DEMTileSetIdentity { get }

    /// Decodes whichever of `keys` the source has. Throws only for
    /// cancellation or a failure of the whole source; one bad tile belongs in
    /// `unreadableTiles`.
    func loadTiles(
        _ keys: [DEMTileKey],
        isCancelled: @Sendable () -> Bool
    ) throws -> DEMTileLoadResult
}

// MARK: - Corrector

enum DEMElevationCorrectionError: Error, Equatable, Sendable {
    /// The tile set's zoom or tile size is outside what the engine samples.
    case unsupportedTileSet
    /// The route exceeds the supported workout size.
    case routeTooLarge
    /// The sampling engine rejected its input: a defect, not a data problem.
    case samplingFailed
}

/// Writes DEM elevation onto a workout's route points and refreshes every
/// result that depends on elevation.
///
/// Precedence is decided here, once per point: a recorded altitude from an
/// onboard barometer outranks DEM, DEM outranks every other recorded altitude,
/// and DEM fills points that have none. A point no present, plausible tile
/// covers keeps its recorded altitude, so a missing or unreadable tile never
/// fails a correction and never invents elevation. Each correction replaces
/// the workout's DEM elevation and correction record completely.
public struct DEMElevationCorrector: Sendable {
    public struct Policy: Hashable, Sendable {
        /// Heights outside this range, such as no-data fill values, are unusable.
        public var plausibleElevationMeters: ClosedRange<Double>
        /// Decoded height bytes one correction may hold. The tile budget follows
        /// from it; handing the heights to the engine briefly doubles it.
        public var maximumDecodedTileBytes: Int
        public var cancellationCheckStride: Int

        public init(
            plausibleElevationMeters: ClosedRange<Double> = -500...9_000,
            maximumDecodedTileBytes: Int = 64 << 20,
            cancellationCheckStride: Int = 2_048
        ) {
            self.plausibleElevationMeters = plausibleElevationMeters
            self.maximumDecodedTileBytes = maximumDecodedTileBytes
            self.cancellationCheckStride = cancellationCheckStride
        }

        public static let standard = Policy()

        /// Tiles of `tileSize` pixels one correction may decode; at least one.
        public func tileBudget(tileSize: Int) -> Int {
            let tileBytes = max(1, tileSize * tileSize * MemoryLayout<Float>.size)
            return min(
                EngineDemLimits.maximumTileCount,
                max(1, maximumDecodedTileBytes / tileBytes)
            )
        }
    }

    public let policy: Policy

    public init(policy: Policy = .standard) {
        self.policy = policy
    }

    /// Samples `source` along the workout's route, writes DEM elevation where
    /// precedence allows, reanalyzes elevation, and records the outcome on the
    /// workout, which is left unchanged if this throws.
    @discardableResult
    public func correct(
        _ workout: inout RunWorkout,
        using source: any DEMTileSource,
        at date: Date = Date(),
        // Task.isCancelled respects cancellation shields, unlike the
        // withUnsafeCurrentTask check this replaced: inside a shield a cancelled
        // task reads as not cancelled and the pipeline completes. No caller in
        // this repository installs a shield.
        isCancelled: @escaping @Sendable () -> Bool = {
            Task.isCancelled
        }
    ) throws -> DEMElevationCorrection {
        let tileSet = source.tileSet
        guard (0...EngineDemLimits.maximumZoom).contains(tileSet.zoom),
              (EngineDemLimits.minimumTileSize...EngineDemLimits.maximumTileSize).contains(tileSet.tileSize)
        else {
            throw DEMElevationCorrectionError.unsupportedTileSet
        }
        let tileBudget = policy.tileBudget(tileSize: tileSet.tileSize)
        let samplingPolicy = samplingPolicy(for: tileSet)

        let record: DEMElevationCorrection
        var demAltitudes = [Double?](repeating: nil, count: workout.routePoints.count)
        if let sampling = try sampleRoute(
            workout.routePoints, source: source, samplingPolicy: samplingPolicy, isCancelled: isCancelled
        ) {
            let result = sampling.result
            var coverage = DEMElevationCoverage()
            coverage.pointCount = workout.routePoints.count
            coverage.sampledPointCount = Int(result.sampledCount)
            coverage.missingTilePointCount = Int(result.missingTileCount)
            coverage.implausibleHeightPointCount = Int(result.implausibleHeightCount)
            coverage.invalidCoordinatePointCount = Int(result.invalidCoordinateCount)
            coverage.outsideProjectionPointCount = Int(result.outsideProjectionCount)
            coverage.plannedTileCount = sampling.plannedTiles.count
            coverage.loadedTileCount = sampling.loaded.count
            coverage.unreadableTileCount = sampling.unreadable.count

            try applyPrecedence(
                result.samples, to: workout,
                demAltitudes: &demAltitudes, coverage: &coverage, isCancelled: isCancelled
            )
            record = DEMElevationCorrection(
                outcome: result.sampledCount > 0 ? .applied : .noCoverage,
                tileSet: tileSet,
                correctedAt: date,
                coverage: coverage,
                missingTiles: sampling.plannedTiles
                    .filter { !sampling.loaded.contains($0) && !sampling.unreadable.contains($0) },
                unreadableTiles: Array(sampling.unreadable)
            )
        } else {
            // Nothing was loaded or sampled, so the workout keeps recorded
            // elevation. The count is a lower bound.
            record = DEMElevationCorrection(
                outcome: .tileBudgetExceeded(
                    minimumRequiredTileCount: tileBudget + 1,
                    tileBudget: tileBudget
                ),
                tileSet: tileSet,
                correctedAt: date
            )
        }

        try apply(demAltitudes, record: record, to: &workout, isCancelled: isCancelled)
        return record
    }

    /// The kernel policy for one tile set: its grid, the tile budget, and
    /// the plausible heights. The tile set must be inside the kernel's limits.
    func samplingPolicy(for tileSet: DEMTileSetIdentity) -> DemSamplingPolicy {
        DemSamplingPolicy(
            zoom: UInt32(tileSet.zoom),
            tileSize: UInt32(tileSet.tileSize),
            maximumTileCount: UInt64(policy.tileBudget(tileSize: tileSet.tileSize)),
            minimumPlausibleElevationMeters: policy.plausibleElevationMeters.lowerBound,
            maximumPlausibleElevationMeters: policy.plausibleElevationMeters.upperBound
        )
    }

    /// One route's DEM samples and the tiles planned for them.
    struct RouteSampling {
        var result: DemSamplingResult
        /// Every planned tile, ascending by (y, x).
        var plannedTiles: [DEMTileKey]
        var loaded: Set<DEMTileKey>
        var unreadable: Set<DEMTileKey>
    }

    /// Plans the tiles the route reads, loads them from `source`, and samples
    /// them. That is two kernel calls per route; `source` runs in Swift
    /// between them, and the kernels never call back. Returns nil when the
    /// route needs more tiles than the budget allows. Cancellation is checked
    /// during conversion and around each kernel call and the tile load, never
    /// inside a kernel call.
    func sampleRoute(
        _ routePoints: [RoutePoint],
        source: any DEMTileSource,
        samplingPolicy: DemSamplingPolicy,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> RouteSampling? {
        guard routePoints.count <= WorkoutImportResourceLimits.maxRoutePointCount else {
            throw DEMElevationCorrectionError.routeTooLarge
        }
        if isCancelled() { throw CancellationError() }
        let samples = try routeSamples(routePoints, isCancelled: isCancelled)

        if isCancelled() { throw CancellationError() }
        guard let planned = try Self.planTiles(samples, policy: samplingPolicy) else { return nil }
        if isCancelled() { throw CancellationError() }

        // Swift decodes whichever planned tiles exist.
        let accepted = planned.isEmpty
            ? (tiles: [], loaded: [], unreadable: [])
            : Self.acceptedTiles(
                try source.loadTiles(planned, isCancelled: isCancelled),
                planned: planned,
                tileSize: Int(samplingPolicy.tileSize)
            )
        if isCancelled() { throw CancellationError() }
        let directory = try Self.tileDirectory(
            accepted.tiles, tileSize: Int(samplingPolicy.tileSize), isCancelled: isCancelled
        )

        if isCancelled() { throw CancellationError() }
        let result: DemSamplingResult
        do {
            result = try DemElevationSampling.sample(
                samples: samples.span, policy: samplingPolicy,
                tiles: directory.keys.span, tileHeights: directory.heights.span
            )
        } catch {
            throw error == .resourceLimit
                ? DEMElevationCorrectionError.routeTooLarge
                : DEMElevationCorrectionError.samplingFailed
        }
        if isCancelled() { throw CancellationError() }
        return RouteSampling(
            result: result, plannedTiles: planned, loaded: accepted.loaded, unreadable: accepted.unreadable
        )
    }

    /// One kernel sample per route point.
    private func routeSamples(
        _ routePoints: [RoutePoint], isCancelled: @Sendable () -> Bool
    ) throws -> [DemRouteSample] {
        let stride = max(1, policy.cancellationCheckStride)
        var samples = [DemRouteSample]()
        samples.reserveCapacity(routePoints.count)
        for (index, point) in routePoints.enumerated() {
            if index.isMultiple(of: stride), isCancelled() { throw CancellationError() }
            samples.append(DemRouteSample(latitudeDegrees: point.latitude, longitudeDegrees: point.longitude))
        }
        return samples
    }

    /// The planning kernel call: every tile the samples read, ascending by
    /// (y, x), or nil when the route needs more tiles than the budget allows.
    private static func planTiles(
        _ samples: [DemRouteSample], policy: DemSamplingPolicy
    ) throws -> [DEMTileKey]? {
        do {
            return try DemTilePlanning.plan(samples: samples.span, policy: policy)
                .tiles.map { DEMTileKey(x: Int($0.x), y: Int($0.y)) }
        } catch {
            switch error {
            case .tileBudgetExceeded: return nil
            case .resourceLimit: throw DEMElevationCorrectionError.routeTooLarge
            case .invalidPolicy, .internalFailure: throw DEMElevationCorrectionError.samplingFailed
            }
        }
    }

    /// The tile directory the sampling kernel reads: keys ascending by
    /// (y, x), with every tile's heights in directory order.
    private static func tileDirectory(
        _ tiles: [DEMDecodedTile], tileSize: Int, isCancelled: @Sendable () -> Bool
    ) throws -> (keys: [DemTileKey], heights: [Float]) {
        var keys = [DemTileKey]()
        keys.reserveCapacity(tiles.count)
        var heights = [Float]()
        heights.reserveCapacity(tiles.count * tileSize * tileSize)
        for tile in tiles.sorted(by: { $0.key < $1.key }) {
            if isCancelled() { throw CancellationError() }
            keys.append(DemTileKey(x: UInt32(tile.key.x), y: UInt32(tile.key.y)))
            heights.append(contentsOf: tile.heightsMeters)
        }
        return (keys, heights)
    }

    /// Elevation precedence per point: a recorded barometric altitude is
    /// kept; otherwise a sampled DEM elevation replaces a recorded altitude or
    /// fills a missing one. Counts each outcome in `coverage`.
    private func applyPrecedence(
        _ demSamples: [DemElevationOutputSample],
        to workout: RunWorkout,
        demAltitudes: inout [Double?],
        coverage: inout DEMElevationCoverage,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let keepsRecorded = workout.recordedAltitudeSensor == .barometric
        let stride = max(1, policy.cancellationCheckStride)
        for (index, point) in workout.routePoints.enumerated() {
            if index.isMultiple(of: stride), isCancelled() {
                throw CancellationError()
            }
            guard demSamples[index].status == .sampled else { continue }
            let elevation = demSamples[index].elevationMeters
            let hasRecorded = point.altitudeMeters?.isFinite == true
            if hasRecorded && keepsRecorded {
                coverage.keptBarometricPointCount += 1
            } else {
                demAltitudes[index] = elevation
                if hasRecorded {
                    coverage.replacedRecordedPointCount += 1
                } else {
                    coverage.filledMissingPointCount += 1
                }
            }
        }
    }

    /// Removes the workout's DEM elevation, reanalyzes with recorded altitude,
    /// and records the opt-out so library passes leave the workout alone.
    public func useRecordedElevation(
        _ workout: inout RunWorkout,
        at date: Date = Date(),
        // Task.isCancelled respects cancellation shields, unlike the
        // withUnsafeCurrentTask check this replaced: inside a shield a cancelled
        // task reads as not cancelled and the pipeline completes. No caller in
        // this repository installs a shield.
        isCancelled: @escaping @Sendable () -> Bool = {
            Task.isCancelled
        }
    ) throws {
        try apply(
            [Double?](repeating: nil, count: workout.routePoints.count),
            record: DEMElevationCorrection(outcome: .optedOut, tileSet: nil, correctedAt: date),
            to: &workout,
            isCancelled: isCancelled
        )
    }

    private func apply(
        _ demAltitudes: [Double?],
        record: DEMElevationCorrection,
        to workout: inout RunWorkout,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        var updated = workout
        var changed = false
        for index in updated.routePoints.indices
        where updated.routePoints[index].demAltitudeMeters != demAltitudes[index] {
            updated.routePoints[index].demAltitudeMeters = demAltitudes[index]
            changed = true
        }
        if changed {
            try WorkoutAnalyzer().reanalyzeAfterElevationChange(
                &updated,
                previousRoutePoints: workout.routePoints,
                isCancelled: isCancelled
            )
        }
        updated.demElevationCorrection = record
        workout = updated
    }

    /// Keeps each planned tile once, at the grid's size, unless the source
    /// called it unreadable. A wrongly sized tile counts as unreadable; a tile
    /// that was never requested, or a repeat, is dropped.
    static func acceptedTiles(
        _ load: DEMTileLoadResult,
        planned: [DEMTileKey],
        tileSize: Int
    ) -> (tiles: [DEMDecodedTile], loaded: Set<DEMTileKey>, unreadable: Set<DEMTileKey>) {
        let plannedKeys = Set(planned)
        var unreadable = Set(load.unreadableTiles).intersection(plannedKeys)
        var loaded = Set<DEMTileKey>()
        var tiles: [DEMDecodedTile] = []
        tiles.reserveCapacity(min(load.tiles.count, plannedKeys.count))
        for tile in load.tiles
        where plannedKeys.contains(tile.key)
            && !unreadable.contains(tile.key)
            && !loaded.contains(tile.key) {
            guard tile.heightsMeters.count == tileSize * tileSize else {
                unreadable.insert(tile.key)
                continue
            }
            loaded.insert(tile.key)
            tiles.append(tile)
        }
        return (tiles, loaded, unreadable)
    }
}
