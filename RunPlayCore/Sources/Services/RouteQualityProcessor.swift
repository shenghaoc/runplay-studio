import Foundation

/// Complete output of route normalization and elevation analysis.
public struct RouteQualityResult: Sendable {
    public let routePoints: [RoutePoint]
    public let elevationProfile: ElevationProfile
    public let diagnostics: RouteQualityDiagnostics
    public let distanceSource: RouteDistanceSource
    public let distanceProvenance: RouteDistanceProvenance
    public let analysisWarnings: [WorkoutAnalysisWarning]

    public init(
        routePoints: [RoutePoint],
        elevationProfile: ElevationProfile,
        diagnostics: RouteQualityDiagnostics,
        distanceSource: RouteDistanceSource,
        distanceProvenance: RouteDistanceProvenance,
        analysisWarnings: [WorkoutAnalysisWarning]
    ) {
        self.routePoints = routePoints
        self.elevationProfile = elevationProfile
        self.diagnostics = diagnostics
        self.distanceSource = distanceSource
        self.distanceProvenance = distanceProvenance
        self.analysisWarnings = analysisWarnings
    }
}

/// Deterministic, platform-neutral GPS and elevation quality pipeline.
public struct RouteQualityProcessor: Sendable {
    public let policy: RouteQualityPolicy

    public init(policy: RouteQualityPolicy = .runningDefault) {
        self.policy = policy
    }

    /// Process locally and cooperatively propagate `CancellationError`.
    public func process(
        _ sourcePoints: [RoutePoint],
        distancePolicy: RouteDistancePolicy = .computeFromCoordinates,
        sortByTimestamp: Bool = true,
        sourceInvalidCoordinatePointCount: Int = 0,
        // Task.isCancelled respects cancellation shields, unlike the
        // withUnsafeCurrentTask check this replaced: inside a shield a cancelled
        // task reads as not cancelled and the pipeline completes. No caller in
        // this repository installs a shield.
        isCancelled: @escaping @Sendable () -> Bool = {
            Task.isCancelled
        }
    ) throws -> RouteQualityResult {
        // Central preflight. Importers reject oversized routes at their own
        // boundaries, but programmatic callers reach this directly — fail here
        // before building the per-point engine input buffer rather than at
        // the engine's higher internal ceiling.
        try WorkoutImportResourceLimits.validateRoutePointCount(sourcePoints.count)

        var diagnostics = RouteQualityDiagnostics(
            invalidCoordinatePointCount: sourceInvalidCoordinatePointCount
        )
        let ordered = try basicFieldValidation(
            sourcePoints,
            sortByTimestamp: sortByTimestamp,
            diagnostics: &diagnostics,
            isCancelled: isCancelled
        )
        guard !ordered.isEmpty else {
            return RouteQualityResult(
                routePoints: [],
                elevationProfile: ElevationProfile(routePoints: [], policy: policy),
                diagnostics: diagnostics,
                distanceSource: .coordinateDerived,
                distanceProvenance: RouteDistanceProvenance(),
                analysisWarnings: []
            )
        }

        // Stages 2–4 run in one route-quality kernel call over the stage 1
        // ordering.
        let geometry = try processGeometry(ordered, distancePolicy: distancePolicy, isCancelled: isCancelled)
        diagnostics.discardedCoordinatePointCount = geometry.discardedCoordinatePointCount
        diagnostics.inferredRouteGapCount = geometry.inferredRouteGapCount

        var retained = geometry.routePoints
        try checkCancellation(index: 0, isCancelled: isCancelled)
        try validateSourceSpeeds(
            in: &retained,
            diagnostics: &diagnostics,
            isCancelled: isCancelled
        )

        let elevation = try ElevationProfile.build(
            routePoints: retained,
            policy: policy,
            isCancelled: isCancelled
        )
        diagnostics.discardedAltitudeSampleCount += elevation.rejectedAltitudeCount

        var warnings: [WorkoutAnalysisWarning] = []
        if diagnostics.discardedCoordinatePointCount > 0 {
            warnings.append(.coordinateOutliersRemoved)
        }
        if diagnostics.inferredRouteGapCount > 0 {
            warnings.append(.implicitRouteGapIntroduced)
        }
        if diagnostics.discardedAltitudeSampleCount > 0 {
            warnings.append(.altitudeOutliersIgnored)
        }
        if !retained.isEmpty, !elevation.profile.hasMeaningfulElevation {
            warnings.append(.insufficientReliableElevation)
        }

        return RouteQualityResult(
            routePoints: retained,
            elevationProfile: elevation.profile,
            diagnostics: diagnostics,
            distanceSource: geometry.distanceSource,
            distanceProvenance: geometry.distanceProvenance,
            analysisWarnings: warnings
        )
    }

    /// The route after the geometry stages, with its distance provenance.
    struct GeometryResult {
        var routePoints: [RoutePoint]
        var discardedCoordinatePointCount: Int
        var inferredRouteGapCount: Int
        var distanceSource: RouteDistanceSource
        var distanceProvenance: RouteDistanceProvenance
    }

    /// Outlier evidence, isolated-point rejection, implicit gap inference,
    /// segment compaction, and distance normalization: one `EngineRouteQuality`
    /// kernel call, with cancellation checked before and after it and while
    /// the retained points are built.
    func processGeometry(
        _ ordered: [RoutePoint],
        distancePolicy: RouteDistancePolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> GeometryResult {
        let kernelPolicy = EngineRouteQualityPolicy(
            maximumRunningSpeed: policy.maximumPlausibleRunningSpeedMetersPerSecond,
            usefulAccuracy: policy.maximumUsefulHorizontalAccuracyMeters,
            minimumSpikeExcess: policy.coordinateSpikeMinimumExcessDistanceMeters,
            minimumSpikeDistortion: policy.coordinateSpikeMinimumDistortionRatio,
            poorAccuracyMultiplier: policy.poorAccuracyEvidenceMultiplier,
            minimumGapDistance: policy.implicitGapMinimumDistanceMeters,
            minimumGapInterval: policy.implicitGapMinimumTimeIntervalSeconds,
            minimumGapRatio: policy.implicitGapMinimumTimeDiscontinuityRatio,
            confirmationCount: UInt64(policy.relocatedClusterConfirmationPointCount),
            maximumClusterStep: policy.relocatedClusterMaximumStepMeters
        )
        if isCancelled() { throw CancellationError() }
        let result: EngineRouteQualityResult
        do {
            switch distancePolicy {
            case .computeFromCoordinates:
                result = try EngineRouteQuality.process(
                    ordered.span, policy: kernelPolicy, distancePolicy: .coordinates,
                    selection: nil, distanceMeters: GeoDistance.engineDistanceMeters
                )
            case .useSuppliedDistancesWhenValid:
                result = try EngineRouteQuality.process(
                    ordered.span, policy: kernelPolicy, distancePolicy: .allSupplied,
                    selection: nil, distanceMeters: GeoDistance.engineDistanceMeters
                )
            case .useSuppliedDistancesPerSegment:
                result = try EngineRouteQuality.process(
                    ordered.span, policy: kernelPolicy, distancePolicy: .suppliedPerSegment,
                    selection: nil, distanceMeters: GeoDistance.engineDistanceMeters
                )
            case .useSuppliedDistancesForSegments(let selected):
                let selection: [UInt8] = ordered.map { selected.contains($0.routeSegmentIndex) ? 1 : 0 }
                result = try EngineRouteQuality.process(
                    ordered.span, policy: kernelPolicy, distancePolicy: .suppliedForSelection,
                    selection: selection.span, distanceMeters: GeoDistance.engineDistanceMeters
                )
            }
        } catch {
            // Cancellation takes precedence over every kernel outcome.
            if isCancelled() { throw CancellationError() }
            throw error
        }
        if isCancelled() { throw CancellationError() }

        var retained: [RoutePoint] = []
        retained.reserveCapacity(result.retainedCount)
        var previousSegment: Int?
        var segmentSources: [RouteDistanceSource] = []
        for (index, sample) in result.samples.enumerated() {
            try checkCancellation(index: index, isCancelled: isCancelled)
            guard sample.retained else { continue }
            if sample.normalizedSegmentIndex != previousSegment {
                segmentSources.append(Self.distanceSource(sample.distanceSource))
                previousSegment = sample.normalizedSegmentIndex
            }
            var point = ordered[index]
            point.routeSegmentIndex = sample.normalizedSegmentIndex
            point.distanceFromStartMeters = sample.normalizedDistance
            retained.append(point)
        }

        return GeometryResult(
            routePoints: retained,
            discardedCoordinatePointCount: result.discardedCount,
            inferredRouteGapCount: result.inferredGapCount,
            distanceSource: Self.distanceSource(result.distanceSource),
            distanceProvenance: RouteDistanceProvenance(segmentSources: segmentSources)
        )
    }

    private static func distanceSource(_ source: EngineRouteDistanceSource) -> RouteDistanceSource {
        switch source {
        case .coordinates: .coordinateDerived
        case .supplied: .deviceSupplied
        case .mixed: .mixed
        }
    }

    /// Compatibility path for synchronous callers that do not own an async task.
    public func processUncancellable(
        _ sourcePoints: [RoutePoint],
        distancePolicy: RouteDistancePolicy = .computeFromCoordinates,
        sortByTimestamp: Bool = true,
        sourceInvalidCoordinatePointCount: Int = 0
    ) -> RouteQualityResult {
        if let result = try? process(
            sourcePoints,
            distancePolicy: distancePolicy,
            sortByTimestamp: sortByTimestamp,
            sourceInvalidCoordinatePointCount: sourceInvalidCoordinatePointCount,
            isCancelled: { false }
        ) {
            return result
        }
        var fallback: [RoutePoint] = []
        fallback.reserveCapacity(sourcePoints.count)
        var cumulativeDistance = 0.0
        var previousPoint: RoutePoint?
        for source in sourcePoints where GeoDistance.isValidCoordinate(
            lat: source.latitude, lon: source.longitude
        ) {
            var point = source
            if let previousPoint, previousPoint.routeSegmentIndex == point.routeSegmentIndex {
                let step = GeoDistance.distanceMeters(
                    fromLat: previousPoint.latitude,
                    lon: previousPoint.longitude,
                    toLat: point.latitude,
                    lon: point.longitude
                )
                cumulativeDistance += step.isFinite ? max(0, step) : 0
            }
            point.distanceFromStartMeters = cumulativeDistance
            fallback.append(point)
            previousPoint = point
        }
        return RouteQualityResult(
            routePoints: fallback,
            elevationProfile: ElevationProfile(routePoints: fallback, policy: policy),
            diagnostics: RouteQualityDiagnostics(
                invalidCoordinatePointCount: sourceInvalidCoordinatePointCount
                    + sourcePoints.count - fallback.count
            ),
            distanceSource: .coordinateDerived,
            distanceProvenance: RouteDistanceProvenance(),
            analysisWarnings: []
        )
    }

    // MARK: - Stage 1: basic validation

    private func basicFieldValidation(
        _ sourcePoints: [RoutePoint],
        sortByTimestamp: Bool,
        diagnostics: inout RouteQualityDiagnostics,
        isCancelled: @Sendable () -> Bool
    ) throws -> [RoutePoint] {
        var valid: [(offset: Int, point: RoutePoint)] = []
        valid.reserveCapacity(sourcePoints.count)

        for (index, source) in sourcePoints.enumerated() {
            try checkCancellation(index: index, isCancelled: isCancelled)
            guard GeoDistance.isValidCoordinate(lat: source.latitude, lon: source.longitude) else {
                diagnostics.invalidCoordinatePointCount += 1
                continue
            }
            let point = sanitizedFields(of: source, diagnostics: &diagnostics)
            valid.append((index, point))
        }

        var ordered = Self.orderedBySegment(valid, sortByTimestamp: sortByTimestamp)
        Self.compactSegmentIndices(&ordered)
        Self.rebuildElapsedSeconds(&ordered)
        return ordered
    }

    /// Drops a non-finite altitude, an invalid or implausible source speed
    /// with its pace, an implausible pace, and an invalid horizontal accuracy,
    /// counting the discarded altitudes and speeds.
    @inline(__always)
    private func sanitizedFields(of source: RoutePoint, diagnostics: inout RouteQualityDiagnostics) -> RoutePoint {
        var point = source
        if let altitude = point.altitudeMeters, !altitude.isFinite {
            point.altitudeMeters = nil
            diagnostics.discardedAltitudeSampleCount += 1
        }

        let sourceSpeedIsValid = point.speedMetersPerSecond.map {
            $0.isFinite && $0 >= 0 && $0 <= policy.maximumSourceSpeedMetersPerSecond
        } ?? true
        if !sourceSpeedIsValid {
            point.speedMetersPerSecond = nil
            point.paceSecondsPerKilometer = nil
            diagnostics.invalidSourceSpeedSampleCount += 1
        } else if let pace = point.paceSecondsPerKilometer {
            let impliedSpeed = pace > 0 ? 1_000 / pace : .infinity
            if !pace.isFinite || pace <= 0
                || impliedSpeed > policy.maximumSourceSpeedMetersPerSecond {
                point.paceSecondsPerKilometer = nil
            }
        }
        if let accuracy = point.horizontalAccuracy, !accuracy.isFinite || accuracy < 0 {
            point.horizontalAccuracy = nil
        }
        return point
    }

    /// The points in ascending source-segment order: each segment by
    /// timestamp, then elapsed time, then source order when `sortByTimestamp`
    /// is set, otherwise in source order.
    private static func orderedBySegment(
        _ valid: [(offset: Int, point: RoutePoint)], sortByTimestamp: Bool
    ) -> [RoutePoint] {
        let grouped = Dictionary(grouping: valid, by: { $0.point.routeSegmentIndex })
        var ordered: [RoutePoint] = []
        ordered.reserveCapacity(valid.count)
        for segmentIndex in grouped.keys.sorted() {
            guard var entries = grouped[segmentIndex] else { continue }
            if sortByTimestamp {
                entries.sort {
                    if $0.point.timestamp == $1.point.timestamp {
                        if $0.point.elapsedSeconds == $1.point.elapsedSeconds {
                            return $0.offset < $1.offset
                        }
                        return $0.point.elapsedSeconds < $1.point.elapsedSeconds
                    }
                    return $0.point.timestamp < $1.point.timestamp
                }
            } else {
                entries.sort { $0.offset < $1.offset }
            }
            ordered.append(contentsOf: entries.map(\.point))
        }
        return ordered
    }

    /// Renumbers the source segments 0, 1, 2… in their order.
    private static func compactSegmentIndices(_ ordered: inout [RoutePoint]) {
        var compactIndex = -1
        var previousSourceSegment: Int?
        for index in ordered.indices {
            if ordered[index].routeSegmentIndex != previousSourceSegment {
                compactIndex += 1
                previousSourceSegment = ordered[index].routeSegmentIndex
            }
            ordered[index].routeSegmentIndex = compactIndex
        }
    }

    /// Rebuilds a non-decreasing elapsed time from the timestamps when they
    /// span time, else from valid supplied elapsed times, else from the index.
    private static func rebuildElapsedSeconds(_ ordered: inout [RoutePoint]) {
        if let first = ordered.first {
            let timestampSpan = ordered.last?.timestamp.timeIntervalSince(first.timestamp) ?? 0
            let useTimestampElapsed = timestampSpan.isFinite && timestampSpan > 0
            let suppliedElapsedIsValid = Self.elapsedSeriesIsValid(ordered)
            let suppliedBase = suppliedElapsedIsValid ? first.elapsedSeconds : 0
            var previousElapsed = 0.0
            for index in ordered.indices {
                let candidate: Double
                if useTimestampElapsed {
                    candidate = ordered[index].timestamp.timeIntervalSince(first.timestamp)
                } else if suppliedElapsedIsValid {
                    candidate = ordered[index].elapsedSeconds - suppliedBase
                } else {
                    candidate = Double(index)
                }
                let finiteCandidate = candidate.isFinite ? max(0, candidate) : previousElapsed
                previousElapsed = max(previousElapsed, finiteCandidate)
                ordered[index].elapsedSeconds = previousElapsed
            }
        }
    }

    // MARK: - Legacy helpers retained in Swift

    private static func suppliedDistanceSeriesIsValid(_ points: [RoutePoint]) -> Bool {
        guard !points.isEmpty else { return false }
        var previous = -Double.infinity
        var previousSegment: Int?
        for point in points {
            if point.routeSegmentIndex != previousSegment {
                previous = -Double.infinity
                previousSegment = point.routeSegmentIndex
            }
            let distance = point.distanceFromStartMeters
            guard distance.isFinite, distance >= 0, distance >= previous else { return false }
            previous = distance
        }
        return true
    }

    private static func elapsedSeriesIsValid(_ points: [RoutePoint]) -> Bool {
        guard !points.isEmpty else { return false }
        var previous = -Double.infinity
        for point in points {
            let elapsed = point.elapsedSeconds
            guard elapsed.isFinite, elapsed >= 0, elapsed >= previous else { return false }
            previous = elapsed
        }
        return true
    }

    // MARK: - Post-geometry Swift stages

    private func validateSourceSpeeds(
        in points: inout [RoutePoint],
        diagnostics: inout RouteQualityDiagnostics,
        isCancelled: @Sendable () -> Bool
    ) throws {
        guard points.count >= 2 else { return }
        for index in 1..<points.count {
            try checkCancellation(index: index, isCancelled: isCancelled)
            let previous = points[index - 1]
            let current = points[index]
            guard previous.routeSegmentIndex == current.routeSegmentIndex,
                  let sourceSpeed = current.speedMetersPerSecond
            else {
                continue
            }
            let interval = current.timestamp.timeIntervalSince(previous.timestamp)
            let distanceDelta = current.distanceFromStartMeters - previous.distanceFromStartMeters
            guard interval.isFinite, interval > 0,
                  distanceDelta.isFinite, distanceDelta >= 0
            else {
                continue
            }
            if distanceDelta == 0 {
                if sourceSpeed > policy.maximumStationarySourceSpeedMetersPerSecond {
                    points[index].speedMetersPerSecond = nil
                    points[index].paceSecondsPerKilometer = nil
                    diagnostics.invalidSourceSpeedSampleCount += 1
                }
                continue
            }
            let normalizedSpeed = distanceDelta / interval
            guard normalizedSpeed > 0 else { continue }
            if sourceSpeed == 0 {
                if normalizedSpeed >= policy.sourceZeroSpeedMovementThresholdMetersPerSecond {
                    points[index].speedMetersPerSecond = nil
                    points[index].paceSecondsPerKilometer = nil
                    diagnostics.invalidSourceSpeedSampleCount += 1
                }
                continue
            }
            let ratio = max(sourceSpeed, normalizedSpeed) / min(sourceSpeed, normalizedSpeed)
            if ratio > policy.maximumSourceSpeedGeometryDisagreementRatio {
                points[index].speedMetersPerSecond = nil
                points[index].paceSecondsPerKilometer = nil
                diagnostics.invalidSourceSpeedSampleCount += 1
            }
        }
    }

    private func checkCancellation(
        index: Int,
        isCancelled: @Sendable () -> Bool
    ) throws {
        if index.isMultiple(of: policy.cancellationCheckStride), isCancelled() {
            throw CancellationError()
        }
    }
}
