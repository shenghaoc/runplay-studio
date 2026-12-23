import GameplayKit
import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// `DEMElevationCorrector` over a synthetic 2×2 tile set crossed by a route:
/// precedence, per-point fallback for missing, unreadable and wrongly sized
/// tiles, the tile budget, the opt-out, and the analysis it refreshes.
@Suite struct DEMElevationCorrectorTests {
    private let date = Date(timeIntervalSinceReferenceDate: 812_000_000)

    @Test func testUnknownSensorAltitudeIsReplacedAcrossEveryTileBoundary() throws {
        let source = SyntheticDEMTiles(height: 250)
        var workout = try importedWorkout(recorded: { _ in 100 })

        let record = try DEMElevationCorrector().correct(&workout, using: source, at: date)

        #expect(source.requests == [SyntheticDEMTiles.block], "one request for exactly the four tiles")
        #expect(record.outcome == .applied)
        #expect(record.tileSet == source.tileSet)
        #expect(record.correctedAt == date)
        let count = workout.routePoints.count
        #expect(record.coverage.pointCount == count)
        #expect(record.coverage.sampledPointCount == count)
        #expect(record.coverage.replacedRecordedPointCount == count)
        #expect(record.coverage.plannedTileCount == 4)
        #expect(record.coverage.loadedTileCount == 4)
        #expect(record.coverage.tileCoverageFraction == 1)
        #expect(record.missingTiles.isEmpty)
        #expect(workout.demElevationCorrection == record)
        #expect(workout.routePoints.allSatisfy { $0.demAltitudeMeters == 250 && $0.altitudeMeters == 100 })
        #expect(!record.shouldRecorrect(with: source.tileSet))
    }

    /// GPS noise on a flat route is phantom climb; flat terrain tiles remove it
    /// from the summary, the splits, and the climb highlights.
    @Test func testFlatTilesRemovePhantomClimbFromEveryElevationResult() throws {
        let random = GKMersenneTwisterRandomSource(seed: 965)
        var noise = 0.0
        let noisy = (0..<SyntheticDEMTiles.routePointCount).map { _ -> Double in
            noise = max(-12, min(12, noise + -2 + Double(random.nextUniform()) * 4))
            return 300 + noise
        }
        var workout = try importedWorkout(recorded: { noisy[$0] })
        let before = workout.summary.elevationGainMeters
        #expect(before > 20, "the noise must be climb to remove")
        #expect(workout.splits.contains { ($0.elevationGainMeters ?? 0) > 0 })

        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 300), at: date)

        #expect(workout.summary.elevationGainMeters == 0)
        #expect(workout.summary.elevationLossMeters == 0)
        #expect(workout.splits.allSatisfy { ($0.elevationGainMeters ?? 0) == 0 })
        #expect(!(workout.segments.contains { $0.type == .biggestClimb || $0.type == .biggestDescent }))
        #expect(
            workout.summary.rawElevationGainMeters == WorkoutAnalyzer.rawElevationTotals(in: workout.routePoints).gain,
            "raw totals stay over recorded altitude"
        )
    }

    /// A route DEM makes perfectly flat has 0 m corrected ascent and descent;
    /// Trends, records, and the library must not fall back to the raw
    /// recorded sum, which is the GPS noise the correction removed.
    @Test func testFlatDEMRunsKeepZeroAscentEverywhereAscentIsTotalled() throws {
        let random = GKMersenneTwisterRandomSource(seed: 17)
        var noise = 0.0
        let noisy = (0..<SyntheticDEMTiles.routePointCount).map { _ -> Double in
            noise = max(-12, min(12, noise + -2 + Double(random.nextUniform()) * 4))
            return 300 + noise
        }
        var workout = try importedWorkout(recorded: { noisy[$0] })
        workout.metadata.startDate = Date(timeIntervalSinceReferenceDate: 700_000_000)
        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 300), at: date)
        #expect(workout.summary.elevationGainMeters == 0)
        #expect(try #require(workout.summary.rawElevationGainMeters) > 50, "the noise the raw sum keeps")

        #expect(workout.hasCorrectedElevationTotals)
        #expect(WorkoutTrendsSummaryRow.make(from: WorkoutSummary(workout))?.ascentMeters == 0)
        #expect(
            PersonalRecordsAggregator.aggregate(workouts: [workout].summaries).row(for: .biggestAscent)?.best == nil,
            "0 m is not a climb record"
        )
        #expect(WorkoutLibraryEntry.make(from: WorkoutSummary(workout), manifestIndex: 0, isFavorite: false).hasCorrectedElevation)

        try DEMElevationCorrector().useRecordedElevation(&workout, at: date)
        #expect(
            WorkoutTrendsSummaryRow.make(from: WorkoutSummary(workout))?.ascentMeters == workout.summary.elevationGainMeters,
            "recorded elevation again: its corrected profile is back"
        )
    }

    @Test func testBarometricAltitudeIsKeptAndOnlyItsGapsAreFilledWithoutASourceStep() throws {
        let gap = 200..<240
        var workout = try importedWorkout(sensor: .barometric, recorded: { gap.contains($0) ? nil : 100 })

        let record = try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 180), at: date)

        #expect(record.outcome == .applied)
        #expect(record.coverage.filledMissingPointCount == gap.count)
        #expect(record.coverage.keptBarometricPointCount == workout.routePoints.count - gap.count)
        #expect(record.coverage.replacedRecordedPointCount == 0)
        for (index, point) in workout.routePoints.enumerated() {
            #expect(point.demAltitudeMeters == (gap.contains(index) ? 180 : nil), "point \(index)")
        }
        #expect(workout.summary.elevationGainMeters == 0, "the 80 m offset between sources is not climb")
        #expect(workout.summary.elevationLossMeters == 0)
    }

    @Test func testMissingTileKeepsRecordedAltitudeThereWithoutFakeClimb() throws {
        let missing = DEMTileKey(x: SyntheticDEMTiles.origin.x + 1, y: SyntheticDEMTiles.origin.y + 1)
        let source = SyntheticDEMTiles(height: 70, tiles: SyntheticDEMTiles.block.filter { $0 != missing })
        var workout = try importedWorkout(recorded: { _ in 100 })

        let record = try DEMElevationCorrector().correct(&workout, using: source, at: date)

        #expect(record.outcome == .applied)
        #expect(record.missingTiles == [missing])
        #expect(record.coverage.missingTileCount == 1)
        #expect(record.coverage.missingTilePointCount > 0)
        #expect(
            record.coverage.sampledPointCount + record.coverage.missingTilePointCount == workout.routePoints.count
        )
        #expect(record.coverage.appliedPointCount == record.coverage.sampledPointCount)
        #expect(workout.routePoints.last?.demAltitudeMeters == nil, "the route ends in the missing tile")
        #expect(workout.summary.elevationGainMeters == 0, "the 30 m step onto recorded altitude is not climb")
        #expect(!(workout.segments.contains { $0.type == .biggestClimb }))
        #expect(record.shouldRecorrect(with: source.tileSet), "the missing tile may be added later")
    }

    @Test func testUnreadableAndWronglySizedTilesFallBackLikeMissingOnes() throws {
        let block = SyntheticDEMTiles.block
        let source = SyntheticDEMTiles(height: 250)
        source.unreadable = [block[3]]
        source.wronglySized = [block[1]]
        var workout = try importedWorkout(recorded: { _ in 100 })

        let record = try DEMElevationCorrector().correct(&workout, using: source, at: date)

        #expect(record.unreadableTiles == [block[1], block[3]])
        #expect(record.coverage.unreadableTileCount == 2)
        #expect(record.coverage.loadedTileCount == 2)
        #expect(record.missingTiles.isEmpty)
        #expect(record.coverage.missingTilePointCount > 0, "points in unreadable tiles lack a tile")
        #expect(workout.routePoints.contains { $0.demAltitudeMeters == nil })
        #expect(record.shouldRecorrect(with: source.tileSet))
    }

    @Test func testRouteOverTheTileBudgetKeepsRecordedAltitudeAndClearsAnEarlierCorrection() throws {
        var workout = try importedWorkout(recorded: { $0 < 100 ? 100 : 130 })
        let recordedGain = workout.summary.elevationGainMeters
        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250), at: date)
        #expect(workout.summary.elevationGainMeters == 0)

        let tight = DEMElevationCorrector(policy: .init(maximumDecodedTileBytes: 32 * 32 * 4))
        let source = SyntheticDEMTiles(height: 250)
        let record = try tight.correct(&workout, using: source, at: date)

        #expect(record.outcome == .tileBudgetExceeded(minimumRequiredTileCount: 2, tileBudget: 1))
        #expect(source.requests.isEmpty, "no tile is decoded for a route over budget")
        #expect(workout.routePoints.allSatisfy { $0.demAltitudeMeters == nil })
        #expect(abs(workout.summary.elevationGainMeters - recordedGain) <= 1e-9)
        #expect(!record.shouldRecorrect(with: source.tileSet))
    }

    @Test func testUsingRecordedElevationRestoresTheRecordedAnalysis() throws {
        var workout = try importedWorkout(recorded: { $0 < 100 ? 100 : 130 })
        let recorded = workout
        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250), at: date)

        try DEMElevationCorrector().useRecordedElevation(&workout, at: date)

        #expect(workout.demElevationCorrection?.outcome == .optedOut)
        #expect(workout.demElevationCorrection?.tileSet == nil)
        #expect(workout.routePoints == recorded.routePoints)
        #expect(workout.summary == recorded.summary)
        // Reanalysis mints new split and segment identifiers; compare values.
        #expect(workout.splits.map(\.elevationGainMeters) == recorded.splits.map(\.elevationGainMeters))
        #expect(workout.splits.map(\.paceSecondsPerKilometer) == recorded.splits.map(\.paceSecondsPerKilometer))
        #expect(workout.segments.map(\.type) == recorded.segments.map(\.type))
        #expect(workout.segments.map(\.elevationDeltaMeters) == recorded.segments.map(\.elevationDeltaMeters))
        #expect(workout.analysisWarnings == recorded.analysisWarnings)
        #expect(workout.qualityDiagnostics == recorded.qualityDiagnostics)
    }

    @Test func testTilesGiveElevationToARouteWithoutAltitudeAndClearItsWarning() throws {
        var workout = try importedWorkout(recorded: { _ in nil })
        #expect(workout.analysisWarnings.contains(.insufficientReliableElevation))

        let record = try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250), at: date)

        #expect(record.coverage.filledMissingPointCount == workout.routePoints.count)
        #expect(!workout.analysisWarnings.contains(.insufficientReliableElevation))
        #expect(WorkoutAnalysisContext(workout: workout).elevationProfile.hasMeaningfulElevation)
    }

    @Test func testAltitudeOutlierWarningFollowsTheSourceWhileSourceDropsAreKept() throws {
        let spike = 150
        var workout = try importedWorkout(recorded: { $0 == spike ? 400 : 100 })
        #expect(workout.qualityDiagnostics.discardedAltitudeSampleCount == 1)
        #expect(workout.analysisWarnings.contains(.altitudeOutliersIgnored))

        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250), at: date)
        #expect(workout.qualityDiagnostics.discardedAltitudeSampleCount == 0, "DEM replaced the spike")
        #expect(!workout.analysisWarnings.contains(.altitudeOutliersIgnored))

        // A non-finite source altitude dropped at import stays counted.
        var withDrop = try importedWorkout(recorded: { $0 == spike ? .nan : 100 })
        #expect(withDrop.qualityDiagnostics.discardedAltitudeSampleCount == 1)
        try DEMElevationCorrector().correct(&withDrop, using: SyntheticDEMTiles(height: 250), at: date)
        #expect(withDrop.qualityDiagnostics.discardedAltitudeSampleCount == 1)
        #expect(withDrop.analysisWarnings.contains(.altitudeOutliersIgnored))
    }

    @Test func testCorrectionChangesOnlyDEMAltitudeOnTheRoutePoints() throws {
        var workout = try importedWorkout(recorded: { _ in 100 })
        let before = workout

        try DEMElevationCorrector().correct(&workout, using: SyntheticDEMTiles(height: 250), at: date)

        var stripped = workout.routePoints
        for index in stripped.indices { stripped[index].demAltitudeMeters = nil }
        #expect(stripped == before.routePoints)
    }

    @Test func testCorrectingAgainWithTheSameTilesChangesOnlyTheDate() throws {
        var workout = try importedWorkout(recorded: { _ in 100 })
        let source = SyntheticDEMTiles(height: 250)
        try DEMElevationCorrector().correct(&workout, using: source, at: date)
        let first = workout

        try DEMElevationCorrector().correct(&workout, using: source, at: date.addingTimeInterval(60))

        #expect(workout.routePoints == first.routePoints)
        #expect(workout.summary == first.summary)
        #expect(workout.demElevationCorrection?.coverage == first.demElevationCorrection?.coverage)
        #expect(workout.demElevationCorrection?.correctedAt == date.addingTimeInterval(60))
    }

    @Test func testCancellationLeavesTheWorkoutUnchanged() throws {
        let original = try importedWorkout(recorded: { _ in 100 })
        // For this 480-point route with stride 64 and four tiles the bridge
        // makes checks 1...26, the corrector's precedence loop makes checks
        // 27...34, and the reanalysis of the changed elevation comes after.
        // One row per place a cancellation can come from.
        let sites: [(limit: Int, site: String)] = [
            (1, "inside the bridge"),
            (27, "the corrector's precedence loop"),
            (35, "reanalysis after DEM elevation was written to the copy"),
        ]
        for (limit, site) in sites {
            var workout = original
            let calls = CallCounter()
            let error = #expect(throws: (any Error).self, "cancelled at check \(limit): \(site)") {
                try DEMElevationCorrector(policy: .init(cancellationCheckStride: 64)).correct(
                    &workout,
                    using: SyntheticDEMTiles(height: 250),
                    at: date,
                    isCancelled: { calls.increment() >= limit }
                )
            }
            if let error {
                #expect(error is CancellationError, "\(site): \(error)")
            }
            #expect(workout.routePoints == original.routePoints, "cancelled at check \(limit): \(site)")
            #expect(workout.demElevationCorrection == nil, Comment(rawValue: site))
        }
    }

    @Test func testUnsupportedTileSetsAreRejected() throws {
        var workout = try importedWorkout(recorded: { _ in 100 })
        // One invalid value per row, each one step outside a bound.
        let unsupported: [(name: String, zoom: Int, tileSize: Int)] = [
            ("zoom above the maximum", 25, 256),
            ("zoom below the minimum", -1, 256),
            ("tile size below the minimum", 12, 1),
            ("tile size above the maximum", 12, 4_097),
        ]
        for (name, zoom, tileSize) in unsupported {
            let source = SyntheticDEMTiles(height: 250, zoom: zoom, tileSize: tileSize)
            let error = #expect(throws: (any Error).self, Comment(rawValue: name)) {
                try DEMElevationCorrector().correct(&workout, using: source)
            }
            if let error {
                #expect((error as? DEMElevationCorrectionError) == .unsupportedTileSet, Comment(rawValue: name))
            }
        }
        #expect(workout.demElevationCorrection == nil)
    }

    // MARK: - Helpers

    private func importedWorkout(
        sensor: RecordedAltitudeSensor = .unknown,
        recorded: (Int) -> Double?,
        heartRate: Double? = nil
    ) throws -> RunWorkout {
        let workout = try SyntheticDEMTiles.importedWorkout(sensor: sensor, recorded: recorded, heartRate: heartRate)
        #expect(workout.routePoints.count == SyntheticDEMTiles.routePointCount, "route quality kept every point")
        return workout
    }

    @Test func testApplyReturnsNilOnFailureAndRethrowsCancellation() throws {
        let original = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        struct Unreadable: Error {}
        let failing = SyntheticDEMTiles(height: 250)
        failing.loadError = Unreadable()

        var workout = original
        #expect(try DEMImportElevationCorrection(source: failing).apply(to: &workout) == nil)
        #expect(workout.routePoints == original.routePoints)
        #expect(workout.demElevationCorrection == nil)

        let error = #expect(throws: (any Error).self) {
            try DEMImportElevationCorrection(source: SyntheticDEMTiles(height: 250))
                .apply(to: &workout, isCancelled: { true })
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(workout.demElevationCorrection == nil)
    }
}

/// In-memory tiles for corrector tests: the block (2130, 1450)–(2131, 1451) at
/// zoom 12 with 32-pixel tiles, or every tile when `tiles` is `nil`, every
/// height the same.
final class SyntheticDEMTiles: DEMTileSource, Sendable {
    static let zoom = 12
    static let tileSize = 32
    static let origin = DEMTileKey(x: 2_130, y: 1_450)
    static let block = [
        origin,
        DEMTileKey(x: origin.x + 1, y: origin.y),
        DEMTileKey(x: origin.x, y: origin.y + 1),
        DEMTileKey(x: origin.x + 1, y: origin.y + 1),
    ]
    /// About 30 m between points over the roughly 14 km diagonal.
    static let routePointCount = 480

    let tileSet: DEMTileSetIdentity
    private let height: Float
    private let tiles: Set<DEMTileKey>?

    private struct State {
        var unreadable: Set<DEMTileKey> = []
        /// Thrown by every load, like a folder that disappeared mid-import.
        var loadError: (any Error)?
        var wronglySized: Set<DEMTileKey> = []
        var requests: [[DEMTileKey]] = []
    }

    private let state = Mutex(State())

    var unreadable: Set<DEMTileKey> {
        get { state.withLock { $0.unreadable } }
        set { state.withLock { $0.unreadable = newValue } }
    }

    /// Thrown by every load, like a folder that disappeared mid-import.
    var loadError: (any Error)? {
        get { state.withLock { $0.loadError } }
        set { state.withLock { $0.loadError = newValue } }
    }

    var wronglySized: Set<DEMTileKey> {
        get { state.withLock { $0.wronglySized } }
        set { state.withLock { $0.wronglySized = newValue } }
    }

    private(set) var requests: [[DEMTileKey]] {
        get { state.withLock { $0.requests } }
        set { state.withLock { $0.requests = newValue } }
    }

    static let folderID = UUID(uuidString: "6A1D1C0E-8E43-4C8B-9D6E-2B7A1C5D9E04")!

    init(
        height: Float,
        tiles: [DEMTileKey]? = block,
        folderID: UUID = folderID,
        zoom: Int = zoom,
        tileSize: Int = tileSize
    ) {
        self.height = height
        self.tiles = tiles.map(Set.init)
        self.tileSet = DEMTileSetIdentity(folderID: folderID, zoom: zoom, tileSize: tileSize)
    }

    func loadTiles(_ keys: [DEMTileKey], isCancelled: @Sendable () -> Bool) throws -> DEMTileLoadResult {
        let snapshot = state.withLock { state in
            state.requests.append(keys)
            return (state.loadError, state.unreadable, state.wronglySized)
        }
        if let loadError = snapshot.0 { throw loadError }
        var result = DEMTileLoadResult()
        for key in keys where tiles?.contains(key) ?? true {
            if snapshot.1.contains(key) {
                result.unreadableTiles.append(key)
            } else {
                let count = tileSet.tileSize * tileSet.tileSize - (snapshot.2.contains(key) ? 1 : 0)
                result.tiles.append(DEMDecodedTile(key: key, heightsMeters: Array(repeating: height, count: count)))
            }
        }
        return result
    }

    /// A route across the block, from inside its north-west tile to inside its
    /// south-east tile through the shared corner region, imported through route
    /// quality and analysis like a file.
    static func importedWorkout(
        sensor: RecordedAltitudeSensor = .unknown,
        recorded: (Int) -> Double?,
        heartRate: Double? = nil
    ) throws -> RunWorkout {
        let points = (0..<routePointCount).map { index -> RoutePoint in
            let t = Double(index) / Double(routePointCount - 1)
            let position = coordinate(tileX: 0.3 + 1.4 * t, tileY: 0.25 + 1.5 * t)
            return RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 700_000_000 + Double(index) * 8),
                latitude: position.latitude,
                longitude: position.longitude,
                altitudeMeters: recorded(index),
                heartRateBPM: heartRate
            )
        }
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "DEM corrector"),
            source: .fit,
            routePoints: points
        )
        workout.recordedAltitudeSensor = sensor
        try WorkoutAnalyzer().normalizeAndAnalyze(&workout, distancePolicy: .computeFromCoordinates)
        return workout
    }

    /// The coordinate at a position in tile units from the block's north-west
    /// corner.
    static func coordinate(tileX: Double, tileY: Double) -> (latitude: Double, longitude: Double) {
        let tiles = Double(1 << zoom)
        let x = (Double(origin.x) + tileX) / tiles
        let y = (Double(origin.y) + tileY) / tiles
        return (atan(sinh(Double.pi * (1 - 2 * y))) * 180 / .pi, x * 360 - 180)
    }
}

private final class CallCounter: Sendable {
    private let count = Mutex(0)

    func increment() -> Int {
        count.withLock {
            $0 += 1
            return $0
        }
    }
}
