import Foundation

/// Analyzes a normalized workout and populates derived metrics.
public struct WorkoutAnalyzer: Sendable {

    /// Athlete inputs for the training-load pass. Importers construct the
    /// analyzer without a profile, so their snapshots carry a default-profile
    /// load; the staleness rule (stored profile differs from the current one)
    /// routes those through recompute exactly like never-computed snapshots.
    private let athleteProfile: AthleteProfile

    /// Reference year for age-derived maximum heart rate. Injectable so the
    /// derivation is testable.
    private let referenceYear: Int

    public init(
        athleteProfile: AthleteProfile = AthleteProfile(),
        referenceYear: Int = Calendar.current.component(.year, from: Date())
    ) {
        self.athleteProfile = athleteProfile
        self.referenceYear = referenceYear
    }

    public static let validHeartRateRange: ClosedRange<Double> = 30...230

    /// Analyze a workout in place using `WorkoutTimeline` as the sole time
    /// authority for the summary, splits, and notable pace windows.
    public func analyze(_ workout: inout RunWorkout) {
        analyze(
            &workout,
            context: WorkoutAnalysisContext(workout: workout),
            policy: .runningDefault
        )
    }

    public func analyze(_ workout: inout RunWorkout, context: WorkoutAnalysisContext) {
        analyze(&workout, context: context, policy: .runningDefault)
    }

    /// Test-only profiled path for `analyze(_:)`.
    ///
    /// Shares the production implementation. Clocks are read only on this path.
    /// Ordinary `analyze` never calls this and never collects timings.
    func analyzeCollectingProfile(
        _ workout: inout RunWorkout,
        policy: RouteQualityPolicy = .runningDefault
    ) -> WorkoutAnalysisPhaseProfile {
        var profile = WorkoutAnalysisPhaseProfile()
        let wallStart = ContinuousClock.now

        let elevation: ElevationProfile
        do {
            let start = ContinuousClock.now
            elevation = ElevationProfile(routePoints: workout.routePoints, policy: policy)
            profile.elevationNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        }

        let timeline: WorkoutTimeline
        do {
            let start = ContinuousClock.now
            timeline = WorkoutTimeline(routePoints: workout.routePoints, elevationProfile: elevation)
            profile.timelineNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        }

        let movement: MovementProfile?
        do {
            let start = ContinuousClock.now
            movement = try? MovementProfile(routePoints: workout.routePoints, timeline: timeline)
            profile.movementProfileNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        }

        // Reuse the already-measured components (same as WorkoutAnalysisContext(workout:)
        // would leave in place) without silently rebuilding timeline.
        let context = WorkoutAnalysisContext(
            prebuiltTimeline: timeline,
            elevationProfile: elevation,
            movementProfile: movement
        )
        // Movement was already measured above; do not double-count inside analyze.
        var analysisProfile: WorkoutAnalysisPhaseProfile? = WorkoutAnalysisPhaseProfile()
        try? analyzeCancellable(
            &workout,
            context: context,
            policy: policy,
            isCancelled: { false },
            profile: &analysisProfile
        )
        if let analysisProfile {
            profile.derivedMetricsNanoseconds = analysisProfile.derivedMetricsNanoseconds
            // Prefer context-build movement time; analyze path reuses it (0 ns).
            if analysisProfile.movementProfileNanoseconds > 0 {
                profile.movementProfileNanoseconds = analysisProfile.movementProfileNanoseconds
            }
            profile.contextRebindNanoseconds = analysisProfile.contextRebindNanoseconds
            profile.summaryNanoseconds = analysisProfile.summaryNanoseconds
            profile.splitsNanoseconds = analysisProfile.splitsNanoseconds
            profile.recordedLapsNanoseconds = analysisProfile.recordedLapsNanoseconds
            profile.segmentsNanoseconds = analysisProfile.segmentsNanoseconds
            profile.warningsNanoseconds = analysisProfile.warningsNanoseconds
        }
        profile.wallNanoseconds = HotspotProfileClock.nanoseconds(
            from: wallStart,
            to: ContinuousClock.now
        )
        return profile
    }

    private func analyze(
        _ workout: inout RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy
    ) {
        var profile: WorkoutAnalysisPhaseProfile? = nil
        try? analyzeCancellable(
            &workout,
            context: context,
            policy: policy,
            isCancelled: { false },
            profile: &profile
        )
    }

    private func analyzeCancellable(
        _ workout: inout RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy,
        isCancelled: @escaping @Sendable () -> Bool,
        profile: inout WorkoutAnalysisPhaseProfile?
    ) throws {
        try throwIfCancelled(isCancelled)

        try measurePhase(into: &profile, keyPath: \.derivedMetricsNanoseconds) {
            try calculateDerivedMetrics(
                &workout,
                timeline: context.timeline,
                policy: policy,
                isCancelled: isCancelled
            )
        }
        try throwIfCancelled(isCancelled)

        // Build movement profile from the (possibly updated) route points
        let movementProfile: MovementProfile
        if let existing = context.movementProfile {
            movementProfile = existing
        } else {
            movementProfile = try HotspotProfileClock.profiled(&profile, \.movementProfileNanoseconds) {
                try MovementProfile(
                    routePoints: workout.routePoints,
                    timeline: context.timeline,
                    isCancelled: isCancelled
                )
            }
        }
        let ctx = HotspotProfileClock.profiled(&profile, \.contextRebindNanoseconds) {
            WorkoutAnalysisContext(
                routePoints: workout.routePoints,
                elevationProfile: context.elevationProfile,
                movementProfile: movementProfile,
                standaloneHeartRateSamples: workout.heartRateSourceSeries
            )
        }

        measurePhase(into: &profile, keyPath: \.summaryNanoseconds) {
            workout.summary = calculateSummary(workout, context: ctx, policy: policy)
        }
        try throwIfCancelled(isCancelled)

        // Training load depends on the summary (active time and speed) and
        // one engine call over same-segment heart-rate intervals, read through
        // the workout's single heart-rate accessor.
        workout.trainingLoad = try TrainingLoadCalculator.compute(
            for: workout,
            profile: athleteProfile,
            referenceYear: referenceYear,
            isCancelled: isCancelled
        )
        try throwIfCancelled(isCancelled)

        try measurePhase(into: &profile, keyPath: \.splitsNanoseconds) {
            workout.splits = try SplitCalculator.calculateSplits(
                from: workout,
                context: ctx,
                policy: policy,
                isCancelled: isCancelled
            )
        }
        try throwIfCancelled(isCancelled)

        // Recorded laps: rederive canonical metrics while preserving source fields.
        // Never fabricate laps from splits or route segments.
        let lapWarnings = try HotspotProfileClock.profiled(&profile, \.recordedLapsNanoseconds) {
            try reanalyzeRecordedLaps(
                &workout,
                context: ctx,
                policy: policy,
                isCancelled: isCancelled
            )
        }

        try measurePhase(into: &profile, keyPath: \.segmentsNanoseconds) {
            let detection = try SegmentDetector.detectSegmentsAndPersonalRecords(
                from: workout,
                context: ctx,
                policy: policy,
                isCancelled: isCancelled
            )
            workout.segments = detection.segments
            workout.personalRecords = WorkoutPersonalRecords(
                windows: detection.records
            )
        }
        try throwIfCancelled(isCancelled)

        measurePhase(into: &profile, keyPath: \.warningsNanoseconds) {
            workout.movementDiagnostics = movementProfile.diagnostics
            refreshAnalysisWarnings(&workout, movementProfile: movementProfile, lapWarnings: lapWarnings)
        }
    }

    /// Replaces the movement and recorded-lap analysis warnings with the ones
    /// this analysis found, keeping every other warning.
    private func refreshAnalysisWarnings(
        _ workout: inout RunWorkout, movementProfile: MovementProfile, lapWarnings: [WorkoutAnalysisWarning]
    ) {
        // Attach movement diagnostics as analysis warnings
        var warnings = workout.analysisWarnings.filter {
            $0 != .movementEstimatedStoppedTime
                && $0 != .movementLowReliability
                && $0 != .recordedLapsMalformedSkipped
                && $0 != .recordedLapSourceTotalsMismatch
        }
        if movementProfile.totalStoppedSeconds > 0 {
            if !warnings.contains(.movementEstimatedStoppedTime) {
                warnings.append(.movementEstimatedStoppedTime)
            }
        }
        // Movement detection judges route points, so the note is about a
        // route. A workout with none has nothing for it to be unreliable
        // about, and the note would claim sparse GPS where there is no GPS.
        if workout.hasRoute, movementProfile.diagnostics.usedConservativeFallback {
            if !warnings.contains(.movementLowReliability) {
                warnings.append(.movementLowReliability)
            }
        }
        for warning in lapWarnings where !warnings.contains(warning) {
            warnings.append(warning)
        }
        workout.analysisWarnings = warnings
    }

    @inline(__always)
    private func measurePhase(
        into profile: inout WorkoutAnalysisPhaseProfile?,
        keyPath: WritableKeyPath<WorkoutAnalysisPhaseProfile, UInt64>,
        _ body: () throws -> Void
    ) rethrows {
        guard profile != nil else {
            try body()
            return
        }
        let start = ContinuousClock.now
        try body()
        profile?[keyPath: keyPath] = HotspotProfileClock.nanoseconds(
            from: start,
            to: ContinuousClock.now
        )
    }

    /// Rederive recorded-lap metrics from source boundaries. Empty collections
    /// stay empty; calculated splits are never treated as source laps.
    private func reanalyzeRecordedLaps(
        _ workout: inout RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> [WorkoutAnalysisWarning] {
        guard !workout.recordedLaps.isEmpty else {
            workout.recordedLapDiagnostics = .empty
            return []
        }

        let result = try RecordedLapAnalyzer.analyze(
            provisionalLaps: workout.recordedLaps,
            routePoints: workout.routePoints,
            context: context,
            source: workout.source,
            cancellationCheckStride: policy.cancellationCheckStride,
            isCancelled: isCancelled
        )
        workout.recordedLaps = result.laps
        workout.recordedLapDiagnostics = result.diagnostics
        return result.warnings
    }

    /// Apply route normalization before analysis. Importers use this path so
    /// cancellation propagates before persistence.
    public func normalizeAndAnalyze(
        _ workout: inout RunWorkout,
        distancePolicy: RouteDistancePolicy,
        policy: RouteQualityPolicy = .runningDefault,
        sourceInvalidCoordinatePointCount: Int = 0,
        // Task.isCancelled respects cancellation shields, unlike the
        // withUnsafeCurrentTask check this replaced: inside a shield a cancelled
        // task reads as not cancelled and the pipeline completes. No caller in
        // this repository installs a shield.
        isCancelled: @escaping @Sendable () -> Bool = {
            Task.isCancelled
        }
    ) throws {
        var profile: WorkoutAnalysisPhaseProfile? = nil
        try normalizeAndAnalyze(
            &workout,
            distancePolicy: distancePolicy,
            policy: policy,
            sourceInvalidCoordinatePointCount: sourceInvalidCoordinatePointCount,
            isCancelled: isCancelled,
            profile: &profile
        )
    }

    /// Test-only profiled path for `normalizeAndAnalyze`.
    ///
    /// Shares the production implementation. Clocks are read only on this path.
    func normalizeAndAnalyzeCollectingProfile(
        _ workout: inout RunWorkout,
        distancePolicy: RouteDistancePolicy,
        policy: RouteQualityPolicy = .runningDefault,
        sourceInvalidCoordinatePointCount: Int = 0,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> WorkoutAnalysisPhaseProfile {
        var profile: WorkoutAnalysisPhaseProfile? = WorkoutAnalysisPhaseProfile()
        let wallStart = ContinuousClock.now
        try normalizeAndAnalyze(
            &workout,
            distancePolicy: distancePolicy,
            policy: policy,
            sourceInvalidCoordinatePointCount: sourceInvalidCoordinatePointCount,
            isCancelled: isCancelled,
            profile: &profile
        )
        var result = profile ?? WorkoutAnalysisPhaseProfile()
        result.wallNanoseconds = HotspotProfileClock.nanoseconds(
            from: wallStart,
            to: ContinuousClock.now
        )
        return result
    }

    private func normalizeAndAnalyze(
        _ workout: inout RunWorkout,
        distancePolicy: RouteDistancePolicy,
        policy: RouteQualityPolicy,
        sourceInvalidCoordinatePointCount: Int,
        isCancelled: @escaping @Sendable () -> Bool,
        profile: inout WorkoutAnalysisPhaseProfile?
    ) throws {
        let quality: RouteQualityResult
        if profile != nil {
            let (result, nanos) = try HotspotProfileClock.measureNanoseconds {
                try RouteQualityProcessor(policy: policy).process(
                    workout.routePoints,
                    distancePolicy: distancePolicy,
                    sourceInvalidCoordinatePointCount: sourceInvalidCoordinatePointCount,
                    isCancelled: isCancelled
                )
            }
            quality = result
            profile?.routeQualityNanoseconds = nanos
        } else {
            quality = try RouteQualityProcessor(policy: policy).process(
                workout.routePoints,
                distancePolicy: distancePolicy,
                sourceInvalidCoordinatePointCount: sourceInvalidCoordinatePointCount,
                isCancelled: isCancelled
            )
        }

        try throwIfCancelled(isCancelled)
        var analyzed = workout
        analyzed.routePoints = quality.routePoints
        analyzed.qualityDiagnostics = quality.diagnostics
        analyzed.routeDistanceSource = quality.distanceSource
        analyzed.routeDistanceProvenance = quality.distanceProvenance
        let nonQualityWarnings = analyzed.analysisWarnings.filter { !$0.isRouteQualityWarning }
        analyzed.analysisWarnings = Self.uniqued(nonQualityWarnings + quality.analysisWarnings)

        // Elevation is produced inside route quality; do not double-count it.
        // Timeline construction is the remaining context-preparation phase.
        let context: WorkoutAnalysisContext
        if profile != nil {
            let timelineStart = ContinuousClock.now
            context = WorkoutAnalysisContext(
                routePoints: quality.routePoints,
                elevationProfile: quality.elevationProfile
            )
            profile?.timelineNanoseconds = HotspotProfileClock.nanoseconds(
                from: timelineStart,
                to: ContinuousClock.now
            )
        } else {
            context = WorkoutAnalysisContext(
                routePoints: quality.routePoints,
                elevationProfile: quality.elevationProfile
            )
        }
        try throwIfCancelled(isCancelled)
        try analyzeCancellable(
            &analyzed,
            context: context,
            policy: policy,
            isCancelled: isCancelled,
            profile: &profile
        )
        try throwIfCancelled(isCancelled)
        workout = analyzed
    }

    /// Recompute every elevation-dependent result after the analysed altitude
    /// of `workout`'s route points changed — DEM elevation written or removed —
    /// while preserving the exact stored route-point payload.
    ///
    /// Route quality is not rerun: the stored points are already normalized,
    /// and only its elevation outputs can change. The discarded-altitude count
    /// swaps the previous profile's rejections for the new profile's, keeping
    /// the non-finite source samples quality dropped at import, and the two
    /// elevation warnings follow the new values. Training load is kept as
    /// stored: no altitude reaches it, and recomputing it here would restamp
    /// it with this analyzer's athlete profile.
    func reanalyzeAfterElevationChange(
        _ workout: inout RunWorkout,
        previousRoutePoints: [RoutePoint],
        policy: RouteQualityPolicy = .runningDefault,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        var analyzed = workout
        var diagnostics = analyzed.qualityDiagnostics
        if diagnostics.discardedAltitudeSampleCount > 0 {
            let previous = try ElevationProfile.build(
                routePoints: previousRoutePoints,
                policy: policy,
                isCancelled: isCancelled
            )
            diagnostics.discardedAltitudeSampleCount -= min(
                diagnostics.discardedAltitudeSampleCount,
                previous.rejectedAltitudeCount
            )
        }
        let current = try ElevationProfile.build(
            routePoints: analyzed.routePoints,
            policy: policy,
            isCancelled: isCancelled
        )
        diagnostics.discardedAltitudeSampleCount += current.rejectedAltitudeCount
        analyzed.qualityDiagnostics = diagnostics

        var warnings = analyzed.analysisWarnings
        func require(_ warning: WorkoutAnalysisWarning, _ present: Bool) {
            if !present {
                warnings.removeAll { $0 == warning }
            } else if !warnings.contains(warning) {
                warnings.append(warning)
            }
        }
        require(.altitudeOutliersIgnored, diagnostics.discardedAltitudeSampleCount > 0)
        require(
            .insufficientReliableElevation,
            !analyzed.routePoints.isEmpty && !current.profile.hasMeaningfulElevation
        )
        analyzed.analysisWarnings = warnings

        let storedRoutePoints = analyzed.routePoints
        let storedTrainingLoad = analyzed.trainingLoad
        var profile: WorkoutAnalysisPhaseProfile? = nil
        try analyzeCancellable(
            &analyzed,
            context: WorkoutAnalysisContext(
                routePoints: storedRoutePoints,
                elevationProfile: current.profile
            ),
            policy: policy,
            isCancelled: isCancelled,
            profile: &profile
        )
        analyzed.routePoints = storedRoutePoints
        analyzed.trainingLoad = storedTrainingLoad
        workout = analyzed
    }

    private func calculateDerivedMetrics(
        _ workout: inout RunWorkout,
        timeline: WorkoutTimeline,
        policy: RouteQualityPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let points = workout.routePoints
        guard points.count >= 2 else { return }

        for index in 1..<points.count {
            if index % policy.cancellationCheckStride == 0 {
                try throwIfCancelled(isCancelled)
            }
            let previous = points[index - 1]
            let current = points[index]
            guard current.routeSegmentIndex == previous.routeSegmentIndex,
                  let previousElapsed = timeline.elapsedSeconds(atPointIndex: index - 1),
                  let currentElapsed = timeline.elapsedSeconds(atPointIndex: index)
            else {
                continue
            }

            if workout.routePoints[index].speedMetersPerSecond == nil,
               let derivedSpeed = Self.derivedSpeed(
                   from: previous, previousElapsed: previousElapsed,
                   to: current, currentElapsed: currentElapsed, policy: policy
               ) {
                workout.routePoints[index].speedMetersPerSecond = derivedSpeed
            }

            Self.applySpeedLimits(to: &workout.routePoints[index], policy: policy)
        }
    }

    /// The speed between two points from their distance and elapsed deltas,
    /// when both are finite and the speed does not exceed the source limit.
    private static func derivedSpeed(
        from previous: RoutePoint, previousElapsed: Double,
        to current: RoutePoint, currentElapsed: Double,
        policy: RouteQualityPolicy
    ) -> Double? {
        let distance = current.distanceFromStartMeters - previous.distanceFromStartMeters
        let elapsed = currentElapsed - previousElapsed
        if distance.isFinite, distance >= 0, elapsed.isFinite, elapsed > 0 {
            let derivedSpeed = distance / elapsed
            if derivedSpeed.isFinite,
               derivedSpeed <= policy.maximumSourceSpeedMetersPerSecond {
                return derivedSpeed
            }
        }
        return nil
    }

    /// A valid positive speed sets the pace; an invalid speed is dropped, and
    /// without a valid positive speed there is no pace.
    private static func applySpeedLimits(to point: inout RoutePoint, policy: RouteQualityPolicy) {
        if let speed = point.speedMetersPerSecond,
           speed.isFinite,
           speed > 0,
           speed <= policy.maximumSourceSpeedMetersPerSecond {
            point.paceSecondsPerKilometer = 1000.0 / speed
        } else {
            if let speed = point.speedMetersPerSecond,
               !speed.isFinite || speed < 0 || speed > policy.maximumSourceSpeedMetersPerSecond {
                point.speedMetersPerSecond = nil
            }
            point.paceSecondsPerKilometer = nil
        }
    }

    private func throwIfCancelled(
        _ isCancelled: @Sendable () -> Bool
    ) throws {
        if isCancelled() { throw CancellationError() }
    }

    private func calculateSummary(
        _ workout: RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy
    ) -> RunSummary {
        let points = workout.routePoints
        guard !points.isEmpty else {
            return Self.withHeartRate(
                Self.routeLessSummary(
                    from: workout.summary,
                    policy: policy
                ),
                from: workout
            )
        }

        let timeline = context.timeline

        let totalDistance = timeline.totalDistanceMeters
        let activeSpeed = Self.speed(
            distanceMeters: totalDistance,
            seconds: timeline.totalActiveSeconds,
            maximumMetersPerSecond: policy.maximumSourceSpeedMetersPerSecond
        )
        let elapsedSpeed = Self.speed(
            distanceMeters: totalDistance,
            seconds: timeline.totalElapsedSeconds,
            maximumMetersPerSecond: policy.maximumSourceSpeedMetersPerSecond
        )
        let activePace = activeSpeed > 0 ? 1_000 / activeSpeed : 0
        let elapsedPace = elapsedSpeed > 0 ? 1_000 / elapsedSpeed : 0
        let movingSpeed = Self.speed(
            distanceMeters: totalDistance,
            seconds: context.movementProfile?.totalMovingSeconds ?? timeline.totalActiveSeconds,
            maximumMetersPerSecond: policy.maximumSourceSpeedMetersPerSecond
        )
        let movingPace = movingSpeed > 0 ? 1_000 / movingSpeed : 0

        let elevationGain = context.elevationProfile.totalAscentMeters ?? 0
        let elevationLoss = context.elevationProfile.totalDescentMeters ?? 0
        let rawElevation = Self.rawElevationTotals(in: points)

        // ⚡ Bolt: Replaced .compactMap { ... }.filter { ... }.reduce chain with inline loop.
        // This avoids intermediate O(N) array allocations for heart rate aggregations.
        //
        // Read through the single heart-rate accessor rather than scanning
        // `points` directly: for a route-bearing FIT/TCX/GPX/JSON workout the
        // accessor maps those same points 1:1 in the same order, so this
        // aggregation is value-identical to the historical loop. For an Apple
        // Health export run it instead reads the standalone series, which is
        // the only place that run's heart rate exists — its route GPX carries
        // position, elevation, speed, course and accuracy but no heart rate.
        let heartRate = Self.heartRateAggregate(in: workout)
        let averageHeartRate = heartRate.average
        let maxHR = heartRate.max

        let powerDynamics = Self.powerAndDynamicsAverages(in: points)

        return RunSummary(
            totalDistanceMeters: totalDistance,
            totalElapsedSeconds: timeline.totalElapsedSeconds,
            totalActiveSeconds: timeline.totalActiveSeconds,
            totalPausedSeconds: timeline.totalPausedSeconds,
            totalMovingSeconds: context.movementProfile?.totalMovingSeconds,
            totalStoppedSeconds: context.movementProfile?.totalStoppedSeconds,
            movingPaceSecondsPerKilometer: movingPace,
            movingAverageSpeedMetersPerSecond: movingSpeed,
            averagePaceSecondsPerKilometer: activePace,
            elapsedPaceSecondsPerKilometer: elapsedPace,
            averageSpeedMetersPerSecond: activeSpeed,
            elapsedAverageSpeedMetersPerSecond: elapsedSpeed,
            elevationGainMeters: elevationGain,
            elevationLossMeters: elevationLoss,
            averageHeartRateBPM: averageHeartRate,
            maxHeartRateBPM: maxHR,
            averagePowerWatts: powerDynamics.averagePowerWatts,
            maxPowerWatts: powerDynamics.maxPowerWatts,
            best20MinutePowerWatts: powerDynamics.best20MinutePowerWatts,
            averageGroundContactTimeMilliseconds: powerDynamics.averageGroundContactTimeMilliseconds,
            averageVerticalOscillationMillimeters: powerDynamics.averageVerticalOscillationMillimeters,
            averageVerticalRatioPercent: powerDynamics.averageVerticalRatioPercent,
            averageStanceTimeBalancePercent: powerDynamics.averageStanceTimeBalancePercent,
            averageStepLengthMeters: powerDynamics.averageStepLengthMeters,
            rawElevationGainMeters: rawElevation.gain,
            rawElevationLossMeters: rawElevation.loss
        )
    }

    /// Summary for a workout that carries no route at all.
    ///
    /// The summary-path invariant: source-supplied distance and duration
    /// survive analysis **only** when `routePoints` is empty, and then only
    /// when the source actually reported them. A routed workout never reaches
    /// this function, so it keeps route-derived distance exactly as before,
    /// including Health-export runs that arrive with a route GPX — which keeps
    /// pace and splits consistent with every other importer.
    ///
    /// An empty route with nothing reported stays an all-zero summary with the
    /// `.gpsDerived` default, which is what every snapshot written before this
    /// change produced; those bytes are unchanged.
    ///
    /// Heart rate is deliberately not carried through here: this function
    /// preserves only what the source reported about distance and duration.
    /// The caller overlays average and maximum heart rate from the workout's
    /// single heart-rate accessor, which for a route-less workout reads the
    /// standalone series.
    static func routeLessSummary(
        from existing: RunSummary,
        policy: RouteQualityPolicy
    ) -> RunSummary {
        let reportedDistance = existing.totalDistanceMeters
        let reportedElapsed = existing.totalElapsedSeconds
        guard reportedDistance > 0 || reportedElapsed > 0 else {
            // Nothing to preserve: reproduce the historical empty summary,
            // including its omitted provenance.
            return RunSummary()
        }

        // A route-less source reports elapsed time only; it carries no pause
        // boundaries, so active time equals elapsed time and pace is the sole
        // speed the source supports. Moving time is set to the active clock and
        // stopped time therefore falls out at zero — the same fallback the
        // designated `RunSummary` initializer applies — rather than inventing a
        // movement split that only a route can evidence.
        let speed = Self.speed(
            distanceMeters: reportedDistance,
            seconds: reportedElapsed,
            maximumMetersPerSecond: policy.maximumSourceSpeedMetersPerSecond
        )
        let pace = speed > 0 ? 1_000 / speed : 0

        return RunSummary(
            totalDistanceMeters: reportedDistance,
            totalElapsedSeconds: reportedElapsed,
            totalActiveSeconds: reportedElapsed,
            totalMovingSeconds: reportedElapsed,
            movingPaceSecondsPerKilometer: pace,
            movingAverageSpeedMetersPerSecond: speed,
            averagePaceSecondsPerKilometer: pace,
            elapsedPaceSecondsPerKilometer: pace,
            averageSpeedMetersPerSecond: speed,
            elapsedAverageSpeedMetersPerSecond: speed,
            distanceProvenance: .sourceReported
        )
    }

    /// Mean and maximum over one workout's valid heart-rate readings.
    ///
    /// The validation range and the unweighted-mean rule live in `Accumulator`
    /// alone, so the routed and route-less summary paths cannot drift. Both
    /// entry points below feed it; they differ only in whether the samples are
    /// already materialized.
    struct HeartRateAggregate {
        var average: Double?
        var max: Double?
    }

    private struct HeartRateAccumulator {
        private var sum: Double = 0
        private var count: Int = 0
        private var maximum: Double? = nil

        mutating func add(_ sample: HeartRateSample) {
            guard let hr = sample.heartRateBPM,
                  WorkoutAnalyzer.validHeartRateRange.contains(hr),
                  hr.isFinite else {
                return
            }
            sum += hr
            count += 1
            if let currentMax = maximum {
                maximum = Swift.max(currentMax, hr)
            } else {
                maximum = hr
            }
        }

        var aggregate: HeartRateAggregate {
            HeartRateAggregate(
                average: count > 0 ? sum / Double(count) : nil,
                max: maximum
            )
        }
    }

    /// Aggregates one workout's heart rate without copying its samples.
    ///
    /// The summary pass runs once per analysis over potentially a million
    /// points, so it visits through the allocation-free accessor rather than
    /// materializing `heartRateSamples`.
    static func heartRateAggregate(
        in workout: RunWorkout
    ) -> HeartRateAggregate {
        var accumulator = HeartRateAccumulator()
        workout.forEachHeartRateSample { accumulator.add($0) }
        return accumulator.aggregate
    }

    /// Overlay heart rate onto a summary that was built without it.
    ///
    /// Used by the route-less path, whose totals come from the source's own
    /// report and which deliberately carries no heart rate of its own. Mutates
    /// only the two heart-rate fields: a route-less workout with no readings
    /// therefore re-encodes byte for byte identically to the pre-accessor
    /// behaviour, because both fields stay `nil` and `nil` is omitted.
    private static func withHeartRate(
        _ summary: RunSummary,
        from workout: RunWorkout
    ) -> RunSummary {
        var updated = summary
        let aggregate = heartRateAggregate(in: workout)
        updated.averageHeartRateBPM = aggregate.average
        updated.maxHeartRateBPM = aggregate.max
        return updated
    }

    /// Power and running-dynamics averages over valid route points, plus the
    /// best 1200-second mean power.
    ///
    /// Same ownership bucket as raw heart-rate/elevation extraction: linear
    /// Swift passes that run once per analysis, never per view. The best
    /// window is time-domain by definition (unlike the distance-domain record
    /// windows in `SegmentDetector`), computed from prefix sums with a
    /// two-pointer window that resets at route-segment boundaries so a pause
    /// can never inflate a "20-minute" effort.
    private struct RunningMean {
        var sum: Double = 0
        var count: Int = 0
        mutating func add(_ value: Double) {
            sum += value
            count += 1
        }
        var mean: Double? { count > 0 ? sum / Double(count) : nil }
    }

    /// The means of the valid running-dynamics values.
    private struct DynamicsMeans {
        var groundContact = RunningMean()
        var verticalOscillation = RunningMean()
        var verticalRatio = RunningMean()
        var stanceTimeBalance = RunningMean()
        var stepLength = RunningMean()

        mutating func add(_ point: RoutePoint) {
            if let value = point.groundContactTimeMilliseconds,
               MetricValidation.isValidGroundContactTime(value) {
                groundContact.add(value)
            }
            if let value = point.verticalOscillationMillimeters,
               MetricValidation.isValidVerticalOscillation(value) {
                verticalOscillation.add(value)
            }
            if let value = point.verticalRatioPercent,
               MetricValidation.isValidVerticalRatio(value) {
                verticalRatio.add(value)
            }
            if let value = point.stanceTimeBalancePercent,
               MetricValidation.isValidStanceTimeBalance(value) {
                stanceTimeBalance.add(value)
            }
            if let value = point.stepLengthMeters,
               MetricValidation.isValidStepLength(value) {
                stepLength.add(value)
            }
        }
    }

    static func powerAndDynamicsAverages(in points: [RoutePoint]) -> PowerAndDynamicsAverages {
        var powerMean = RunningMean()
        var maxPower: Double?
        var dynamics = DynamicsMeans()

        for point in points {
            if let power = point.powerWatts, MetricValidation.isValidPower(power) {
                powerMean.add(power)
                if let currentMax = maxPower {
                    maxPower = max(currentMax, power)
                } else {
                    maxPower = power
                }
            }
            dynamics.add(point)
        }

        return PowerAndDynamicsAverages(
            averagePowerWatts: powerMean.mean,
            maxPowerWatts: maxPower,
            best20MinutePowerWatts: bestTimeWindowMeanPower(in: points, windowSeconds: 1_200),
            averageGroundContactTimeMilliseconds: dynamics.groundContact.mean,
            averageVerticalOscillationMillimeters: dynamics.verticalOscillation.mean,
            averageVerticalRatioPercent: dynamics.verticalRatio.mean,
            averageStanceTimeBalancePercent: dynamics.stanceTimeBalance.mean,
            averageStepLengthMeters: dynamics.stepLength.mean
        )
    }

    struct PowerAndDynamicsAverages: Sendable, Equatable {
        var averagePowerWatts: Double?
        var maxPowerWatts: Double?
        var best20MinutePowerWatts: Double?
        var averageGroundContactTimeMilliseconds: Double?
        var averageVerticalOscillationMillimeters: Double?
        var averageVerticalRatioPercent: Double?
        var averageStanceTimeBalancePercent: Double?
        var averageStepLengthMeters: Double?
    }

    /// Highest mean valid power over any `windowSeconds` window that fits
    /// inside one route segment. Windows never span a segment boundary, so a
    /// pause cannot contribute empty time to a best-effort mean; runs shorter
    /// than the window inside every segment return nil.
    static func bestTimeWindowMeanPower(
        in points: [RoutePoint],
        windowSeconds: Double
    ) -> Double? {
        guard windowSeconds > 0, points.count >= 2 else { return nil }

        // Prefix sums of valid power make each window evaluation O(1).
        var powerPrefix = [Double](repeating: 0, count: points.count + 1)
        var countPrefix = [Int](repeating: 0, count: points.count + 1)
        for (index, point) in points.enumerated() {
            var value = 0.0
            var validCount = 0
            if let power = point.powerWatts, MetricValidation.isValidPower(power) {
                value = power
                validCount = 1
            }
            powerPrefix[index + 1] = powerPrefix[index] + value
            countPrefix[index + 1] = countPrefix[index] + validCount
        }

        let normalSampleGap = Self.normalSampleGap(in: points)
        // A gap more than this inside the window means its samples are not a
        // continuous effort. The 30 s floor keeps isolated dropouts on a
        // 1-second recording from rejecting an otherwise complete window.
        let oversizedGapPrefix = Self.oversizedGapPrefix(
            in: points,
            maximumInternalGap: max(3 * normalSampleGap, 30)
        )
        var bestMean: Double?
        var windowStart = 0

        for endIndex in points.indices {
            let endTime = points[endIndex].timestamp.timeIntervalSinceReferenceDate
            if points[endIndex].routeSegmentIndex != points[windowStart].routeSegmentIndex {
                windowStart = endIndex
            }
            while windowStart < endIndex,
                   endTime - points[windowStart].timestamp.timeIntervalSinceReferenceDate > windowSeconds {
                windowStart += 1
            }
            // The trailing window's own samples must cover nearly all of it.
            // A long stop inside one segment otherwise leaves a shorter
            // stretch counting as a full 20-minute effort.
            let windowSpan = endTime
                - points[windowStart].timestamp.timeIntervalSinceReferenceDate
            guard windowSpan >= windowSeconds - normalSampleGap else { continue }
            guard oversizedGapPrefix[endIndex] == oversizedGapPrefix[windowStart] else { continue }

            let sum = powerPrefix[endIndex + 1] - powerPrefix[windowStart]
            let count = countPrefix[endIndex + 1] - countPrefix[windowStart]
            guard count > 0 else { continue }
            let mean = sum / Double(count)
            if mean.isFinite {
                bestMean = max(bestMean ?? 0, mean)
            }
        }

        return bestMean
    }

    /// Prefix counts of gaps that exceed the allowed internal gap, so a candidate
    /// window can tell in O(1) whether it contains one.
    private static func oversizedGapPrefix(
        in points: [RoutePoint],
        maximumInternalGap: Double
    ) -> [Int] {
        var prefix = [Int](repeating: 0, count: points.count)
        for index in 1..<points.count {
            let gap = points[index].timestamp.timeIntervalSinceReferenceDate
                - points[index - 1].timestamp.timeIntervalSinceReferenceDate
            prefix[index] = prefix[index - 1] + (gap > maximumInternalGap ? 1 : 0)
        }
        return prefix
    }

    /// The normal gap between consecutive samples: the median positive gap
    /// between samples in one route segment. Capped at 60 s so sparse or
    /// gappy recordings cannot make a mostly empty window look full.
    private static func normalSampleGap(in points: [RoutePoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var gaps: [Double] = []
        gaps.reserveCapacity(points.count - 1)
        for index in 1..<points.count where
            points[index].routeSegmentIndex == points[index - 1].routeSegmentIndex {
            let gap = points[index].timestamp.timeIntervalSinceReferenceDate
                - points[index - 1].timestamp.timeIntervalSinceReferenceDate
            if gap.isFinite, gap > 0 {
                gaps.append(gap)
            }
        }
        guard !gaps.isEmpty else { return 0 }
        gaps.sort()
        let median: Double
        if gaps.count.isMultiple(of: 2) {
            median = (gaps[gaps.count / 2 - 1] + gaps[gaps.count / 2]) / 2
        } else {
            median = gaps[gaps.count / 2]
        }
        return min(median, 60)
    }

    /// Raw adjacent-delta elevation totals over source-altitude pairs.
    ///
    /// This is an extraction-stage sum, deliberately in Swift alongside raw
    /// metric extraction: it runs once per analysis (never per Trends open)
    /// and is linear with a trivial constant. It applies no spike rejection,
    /// smoothing, or deadband, so it overcounts receiver noise by design; the
    /// corrected profile remains the preferred source. Adjacent points count
    /// only within the same route segment, and pairs with a missing altitude
    /// on either side are skipped. Returns `nil` totals when no adjacent
    /// finite-altitude pair exists.
    static func rawElevationTotals(
        in points: [RoutePoint]
    ) -> (gain: Double?, loss: Double?) {
        guard points.count > 1 else { return (nil, nil) }
        var gain = 0.0
        var loss = 0.0
        var pairs = 0
        var previous: (segment: Int, altitude: Double)? = nil
        for point in points {
            guard let altitude = point.altitudeMeters, altitude.isFinite else {
                previous = nil
                continue
            }
            if let prior = previous, prior.segment == point.routeSegmentIndex {
                let delta = altitude - prior.altitude
                if delta > 0 {
                    gain += delta
                } else if delta < 0 {
                    loss -= delta
                }
                pairs += 1
            }
            previous = (point.routeSegmentIndex, altitude)
        }
        guard pairs > 0 else { return (nil, nil) }
        return (gain, loss)
    }

    private static func speed(
        distanceMeters: Double,
        seconds: Double,
        maximumMetersPerSecond: Double
    ) -> Double {
        guard seconds.isFinite,
              seconds > 0,
              distanceMeters.isFinite,
              distanceMeters > 0
        else {
            return 0
        }
        let value = distanceMeters / seconds
        guard value.isFinite, value <= maximumMetersPerSecond else { return 0 }
        return value
    }

    private static func uniqued(_ warnings: [WorkoutAnalysisWarning]) -> [WorkoutAnalysisWarning] {
        var seen: Set<WorkoutAnalysisWarning> = []
        return warnings.filter { seen.insert($0).inserted }
    }
}
