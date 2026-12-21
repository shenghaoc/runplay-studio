import Foundation

/// Builds a deterministic route metric profile for native map coloring.
///
/// Single source of truth for pace, heart-rate, power, and corrected-elevation
/// interval semantics. Platform and UI must not recompute metrics independently.
public struct RouteMetricProfileBuilder: Sendable {
    public init() {}

    // MARK: - Public API

    public func build(
        workout: RunWorkout,
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy = .runningDefault,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RouteMetricProfile {
        try build(
            routePoints: workout.routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled
        )
    }

    public func build(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy = .runningDefault,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RouteMetricProfile {
        var profile: RouteMetricPhaseProfile? = nil
        return try build(
            routePoints: routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled,
            profile: &profile
        )
    }

    /// Test-only profiled path. Shares the production implementation.
    func buildCollectingProfile(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy = .runningDefault,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> (profile: RouteMetricProfile, phaseProfile: RouteMetricPhaseProfile) {
        var phase: RouteMetricPhaseProfile? = RouteMetricPhaseProfile()
        let wallStart = ContinuousClock.now
        let built = try build(
            routePoints: routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled,
            profile: &phase
        )
        var result = phase ?? RouteMetricPhaseProfile()
        result.wallNanoseconds = HotspotProfileClock.nanoseconds(
            from: wallStart,
            to: ContinuousClock.now
        )
        return (built, result)
    }

    private func build(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool,
        profile: inout RouteMetricPhaseProfile?
    ) throws -> RouteMetricProfile {
        if profile != nil {
            let start = ContinuousClock.now
            if isCancelled() { throw CancellationError() }
            profile?.inputValidationNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else if isCancelled() {
            throw CancellationError()
        }

        switch mode {
        case .solid:
            return solidProfile(routePoints: routePoints, policy: policy)
        case .pace:
            return try paceProfile(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: isCancelled,
                profile: &profile
            )
        case .heartRate:
            return try heartRateProfile(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: isCancelled,
                profile: &profile
            )
        case .power:
            return try powerProfile(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: isCancelled
            )
        case .correctedElevation:
            return try elevationProfile(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: isCancelled,
                profile: &profile
            )
        }
    }

    /// Lightweight availability probe without full line coalescing.
    public func availability(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy = .runningDefault,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RouteMetricModeAvailability {
        try probe(
            routePoints: routePoints,
            context: context,
            policy: policy,
            isCancelled: isCancelled
        ).availability
    }

    /// Build availability and all three metric profiles in one reusable probe.
    public func probe(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy = .runningDefault,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RouteMetricProfileProbe {
        if isCancelled() { throw CancellationError() }

        let pace = try build(
            routePoints: routePoints,
            context: context,
            mode: .pace,
            policy: policy,
            isCancelled: isCancelled
        )
        if isCancelled() { throw CancellationError() }
        let hr = try build(
            routePoints: routePoints,
            context: context,
            mode: .heartRate,
            policy: policy,
            isCancelled: isCancelled
        )
        if isCancelled() { throw CancellationError() }
        let power = try build(
            routePoints: routePoints,
            context: context,
            mode: .power,
            policy: policy,
            isCancelled: isCancelled
        )
        if isCancelled() { throw CancellationError() }
        let elev = try build(
            routePoints: routePoints,
            context: context,
            mode: .correctedElevation,
            policy: policy,
            isCancelled: isCancelled
        )

        let availability = RouteMetricModeAvailability(
            solid: true,
            pace: isModeEnabled(profile: pace, policy: policy, coverageFloor: policy.minimumValidCoverageFraction),
            heartRate: isModeEnabled(
                profile: hr,
                policy: policy,
                coverageFloor: policy.minimumHeartRateCoverageFraction
            ),
            power: isModeEnabled(
                profile: power,
                policy: policy,
                coverageFloor: policy.minimumPowerCoverageFraction
            ),
            correctedElevation: isModeEnabled(
                profile: elev,
                policy: policy,
                coverageFloor: policy.minimumElevationCoverageFraction
            ),
            heartRateCoverageFraction: hr.validCoverageFraction,
            elevationCoverageFraction: elev.validCoverageFraction,
            paceCoverageFraction: pace.validCoverageFraction,
            powerCoverageFraction: power.validCoverageFraction
        )
        return RouteMetricProfileProbe(
            availability: availability,
            paceProfile: pace,
            heartRateProfile: hr,
            powerProfile: power,
            correctedElevationProfile: elev
        )
    }

    // MARK: - Solid

    private func solidProfile(
        routePoints: [RoutePoint],
        policy: RouteMetricColorPolicy
    ) -> RouteMetricProfile {
        let total = totalRouteDistance(routePoints)
        return RouteMetricProfile(
            mode: .solid,
            intervals: [],
            scale: nil,
            validCoverageDistanceMeters: total,
            totalRouteDistanceMeters: total,
            diagnostics: RouteMetricDiagnostics(
                intervalCount: 0,
                validIntervalCount: 0,
                noDataIntervalCount: 0,
                validCoverageFraction: total > 0 ? 1 : 0,
                bucketCount: policy.bucketCount
            )
        )
    }

    // MARK: - Pace

    private func paceProfile(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool,
        profile: inout RouteMetricPhaseProfile?
    ) throws -> RouteMetricProfile {
        let raw: [RawInterval]
        if profile != nil {
            let start = ContinuousClock.now
            raw = try rawIntervals(
                routePoints: routePoints,
                isCancelled: isCancelled
            ) { startPoint, endPoint, startIndex, endIndex in
                Self.paceMetric(
                    start: startPoint,
                    end: endPoint,
                    startIndex: startIndex,
                    endIndex: endIndex,
                    context: context,
                    policy: policy
                )
            }
            profile?.metricExtractionNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else {
            raw = try rawIntervals(
                routePoints: routePoints,
                isCancelled: isCancelled
            ) { startPoint, endPoint, startIndex, endIndex in
                Self.paceMetric(
                    start: startPoint,
                    end: endPoint,
                    startIndex: startIndex,
                    endIndex: endIndex,
                    context: context,
                    policy: policy
                )
            }
        }

        let smoothed: [Double?]
        if profile != nil {
            let start = ContinuousClock.now
            smoothed = try smoothDistanceDomain(
                rawValues: raw.map(\.metricValue),
                intervals: raw,
                halfWindowMeters: policy.paceSmoothingHalfWindowMeters,
                isCancelled: isCancelled
            )
            profile?.smoothingNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else {
            smoothed = try smoothDistanceDomain(
                rawValues: raw.map(\.metricValue),
                intervals: raw,
                halfWindowMeters: policy.paceSmoothingHalfWindowMeters,
                isCancelled: isCancelled
            )
        }

        if profile != nil {
            let start = ContinuousClock.now
            let result = try finalizeProfile(
                mode: .pace,
                routePoints: routePoints,
                rawIntervals: raw,
                smoothedValues: smoothed,
                direction: .lowerIsBetter,
                policy: policy,
                formatLower: { DisplayFormatter.formatPace($0) },
                formatMedian: { DisplayFormatter.formatPace($0) },
                formatUpper: { DisplayFormatter.formatPace($0) },
                isCancelled: isCancelled
            )
            profile?.scaleBucketNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
            return result
        }
        return try finalizeProfile(
            mode: .pace,
            routePoints: routePoints,
            rawIntervals: raw,
            smoothedValues: smoothed,
            direction: .lowerIsBetter,
            policy: policy,
            formatLower: { DisplayFormatter.formatPace($0) },
            formatMedian: { DisplayFormatter.formatPace($0) },
            formatUpper: { DisplayFormatter.formatPace($0) },
            isCancelled: isCancelled
        )
    }

    private static func paceMetric(
        start: RoutePoint,
        end: RoutePoint,
        startIndex: Int,
        endIndex: Int,
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy
    ) -> Double? {
        let distance = end.distanceFromStartMeters - start.distanceFromStartMeters
        guard distance > 0 else { return nil }

        let startActive = context.timeline.activeSeconds(atPointIndex: startIndex) ?? 0
        let endActive = context.timeline.activeSeconds(atPointIndex: endIndex) ?? 0
        let activeDelta = endActive - startActive
        guard activeDelta > 0, activeDelta.isFinite else { return nil }

        let pace = (activeDelta / distance) * 1000.0
        guard pace.isFinite,
              policy.validPaceRangeSecondsPerKm.contains(pace)
        else { return nil }
        return pace
    }

    // MARK: - Heart rate

    private func heartRateProfile(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool,
        profile: inout RouteMetricPhaseProfile?
    ) throws -> RouteMetricProfile {
        let timeline = context.timeline
        let raw: [RawInterval]
        if profile != nil {
            let start = ContinuousClock.now
            raw = try rawIntervals(routePoints: routePoints, isCancelled: isCancelled) {
                startPoint, endPoint, startIndex, endIndex in
                Self.heartRateMetric(
                    start: startPoint,
                    end: endPoint,
                    startIndex: startIndex,
                    endIndex: endIndex,
                    timeline: timeline,
                    policy: policy,
                    validatedHR: { self.validatedHR($0, policy: policy) }
                )
            }
            profile?.metricExtractionNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else {
            raw = try rawIntervals(routePoints: routePoints, isCancelled: isCancelled) {
                startPoint, endPoint, startIndex, endIndex in
                Self.heartRateMetric(
                    start: startPoint,
                    end: endPoint,
                    startIndex: startIndex,
                    endIndex: endIndex,
                    timeline: timeline,
                    policy: policy,
                    validatedHR: { self.validatedHR($0, policy: policy) }
                )
            }
        }

        let smoothed: [Double?]
        if profile != nil {
            let start = ContinuousClock.now
            smoothed = try smoothDistanceDomain(
                rawValues: raw.map(\.metricValue),
                intervals: raw,
                halfWindowMeters: policy.heartRateSmoothingHalfWindowMeters,
                isCancelled: isCancelled
            )
            profile?.smoothingNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else {
            smoothed = try smoothDistanceDomain(
                rawValues: raw.map(\.metricValue),
                intervals: raw,
                halfWindowMeters: policy.heartRateSmoothingHalfWindowMeters,
                isCancelled: isCancelled
            )
        }

        if profile != nil {
            let start = ContinuousClock.now
            let result = try finalizeProfile(
                mode: .heartRate,
                routePoints: routePoints,
                rawIntervals: raw,
                smoothedValues: smoothed,
                direction: .higherIsMore,
                policy: policy,
                formatLower: { DisplayFormatter.formatHeartRate($0) },
                formatMedian: { DisplayFormatter.formatHeartRate($0) },
                formatUpper: { DisplayFormatter.formatHeartRate($0) },
                isCancelled: isCancelled
            )
            profile?.scaleBucketNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
            return result
        }
        return try finalizeProfile(
            mode: .heartRate,
            routePoints: routePoints,
            rawIntervals: raw,
            smoothedValues: smoothed,
            direction: .higherIsMore,
            policy: policy,
            formatLower: { DisplayFormatter.formatHeartRate($0) },
            formatMedian: { DisplayFormatter.formatHeartRate($0) },
            formatUpper: { DisplayFormatter.formatHeartRate($0) },
            isCancelled: isCancelled
        )
    }

    private static func heartRateMetric(
        start: RoutePoint,
        end: RoutePoint,
        startIndex: Int,
        endIndex: Int,
        timeline: WorkoutTimeline,
        policy: RouteMetricColorPolicy,
        validatedHR: (Double?) -> Double?
    ) -> Double? {
        let hr1 = validatedHR(start.heartRateBPM)
        let hr2 = validatedHR(end.heartRateBPM)

        if let h1 = hr1, let h2 = hr2 {
            return (h1 + h2) / 2
        }

        guard let single = hr1 ?? hr2 else { return nil }
        let startElapsed = timeline.elapsedSeconds(atPointIndex: startIndex) ?? start.elapsedSeconds
        let endElapsed = timeline.elapsedSeconds(atPointIndex: endIndex) ?? end.elapsedSeconds
        let gap = abs(endElapsed - startElapsed)
        guard gap.isFinite, gap <= policy.maximumHeartRateEndpointGapSeconds else {
            return nil
        }
        return single
    }

    // MARK: - Power

    /// Shared no-scale placeholder used when a probe cannot produce a power
    /// profile; keeps direct `RouteMetricProfileProbe` construction simple.
    public static let emptyPowerProfile = RouteMetricProfile(
        mode: .power,
        intervals: [],
        scale: nil,
        validCoverageDistanceMeters: 0,
        totalRouteDistanceMeters: 0,
        diagnostics: RouteMetricDiagnostics(
            intervalCount: 0,
            validIntervalCount: 0,
            noDataIntervalCount: 0,
            validCoverageFraction: 0,
            bucketCount: RouteMetricColorPolicy.runningDefault.bucketCount
        )
    )

    /// Power interval profile, mirroring heart rate: endpoint mean with a
    /// single-endpoint gap guard, distance-domain smoothing, then the shared
    /// engine scale/bucket finalization with `higherIsMore` direction.
    private func powerProfile(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        let timeline = context.timeline
        let raw = try rawIntervals(routePoints: routePoints, isCancelled: isCancelled) {
            startPoint, endPoint, startIndex, endIndex in
            Self.powerMetric(
                start: startPoint,
                end: endPoint,
                startIndex: startIndex,
                endIndex: endIndex,
                timeline: timeline,
                policy: policy,
                validatedPower: { self.validatedPower($0, policy: policy) }
            )
        }

        let smoothed = try smoothDistanceDomain(
            rawValues: raw.map(\.metricValue),
            intervals: raw,
            halfWindowMeters: policy.powerSmoothingHalfWindowMeters,
            isCancelled: isCancelled
        )

        return try finalizeProfile(
            mode: .power,
            routePoints: routePoints,
            rawIntervals: raw,
            smoothedValues: smoothed,
            direction: .higherIsMore,
            policy: policy,
            formatLower: { DisplayFormatter.formatPower($0) },
            formatMedian: { DisplayFormatter.formatPower($0) },
            formatUpper: { DisplayFormatter.formatPower($0) },
            isCancelled: isCancelled
        )
    }

    private static func powerMetric(
        start: RoutePoint,
        end: RoutePoint,
        startIndex: Int,
        endIndex: Int,
        timeline: WorkoutTimeline,
        policy: RouteMetricColorPolicy,
        validatedPower: (Double?) -> Double?
    ) -> Double? {
        let power1 = validatedPower(start.powerWatts)
        let power2 = validatedPower(end.powerWatts)

        if let p1 = power1, let p2 = power2 {
            return (p1 + p2) / 2
        }

        guard let single = power1 ?? power2 else { return nil }
        let startElapsed = timeline.elapsedSeconds(atPointIndex: startIndex) ?? start.elapsedSeconds
        let endElapsed = timeline.elapsedSeconds(atPointIndex: endIndex) ?? end.elapsedSeconds
        let gap = abs(endElapsed - startElapsed)
        guard gap.isFinite, gap <= policy.maximumPowerEndpointGapSeconds else {
            return nil
        }
        return single
    }

    // MARK: - Corrected elevation

    private func elevationProfile(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool,
        profile: inout RouteMetricPhaseProfile?
    ) throws -> RouteMetricProfile {
        let elevation = context.elevationProfile
        guard elevation.hasMeaningfulElevation else {
            let raw = try rawIntervals(
                routePoints: routePoints,
                isCancelled: isCancelled
            ) { _, _, _, _ in nil }
            return try finalizeProfile(
                mode: .correctedElevation,
                routePoints: routePoints,
                rawIntervals: raw,
                smoothedValues: Array(repeating: nil, count: raw.count),
                direction: .higherIsMore,
                policy: policy,
                minimumScaleSpan: policy.minimumElevationSpanMeters,
                formatLower: { DisplayFormatter.formatElevation($0) },
                formatMedian: { DisplayFormatter.formatElevation($0) },
                formatUpper: { DisplayFormatter.formatElevation($0) },
                isCancelled: isCancelled
            )
        }
        let raw: [RawInterval]
        if profile != nil {
            let start = ContinuousClock.now
            var elevationSamplesByPointID: [UUID: ElevationProfileSample] = [:]
            elevationSamplesByPointID.reserveCapacity(elevation.samples.count)
            for sample in elevation.samples {
                elevationSamplesByPointID[sample.routePointID] = sample
            }
            raw = try rawIntervals(
                routePoints: routePoints,
                isCancelled: isCancelled
            ) { startPoint, endPoint, startIndex, endIndex in
                guard let e1 = self.correctedAltitude(
                    at: startIndex,
                    point: startPoint,
                    profile: elevation,
                    samplesByPointID: elevationSamplesByPointID
                ),
                let e2 = self.correctedAltitude(
                    at: endIndex,
                    point: endPoint,
                    profile: elevation,
                    samplesByPointID: elevationSamplesByPointID
                ) else {
                    return nil
                }
                return (e1 + e2) / 2
            }
            profile?.metricExtractionNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
        } else {
            var elevationSamplesByPointID: [UUID: ElevationProfileSample] = [:]
            elevationSamplesByPointID.reserveCapacity(elevation.samples.count)
            for sample in elevation.samples {
                elevationSamplesByPointID[sample.routePointID] = sample
            }
            raw = try rawIntervals(
                routePoints: routePoints,
                isCancelled: isCancelled
            ) { startPoint, endPoint, startIndex, endIndex in
                guard let e1 = self.correctedAltitude(
                    at: startIndex,
                    point: startPoint,
                    profile: elevation,
                    samplesByPointID: elevationSamplesByPointID
                ),
                let e2 = self.correctedAltitude(
                    at: endIndex,
                    point: endPoint,
                    profile: elevation,
                    samplesByPointID: elevationSamplesByPointID
                ) else {
                    return nil
                }
                return (e1 + e2) / 2
            }
        }

        // Elevation is already corrected/smoothed in ElevationProfile; do not
        // re-smooth. Pass raw values through as the smoothed series.
        let values = raw.map(\.metricValue)
        if profile != nil {
            profile?.smoothingNanoseconds = 0
        }

        if profile != nil {
            let start = ContinuousClock.now
            let result = try finalizeProfile(
                mode: .correctedElevation,
                routePoints: routePoints,
                rawIntervals: raw,
                smoothedValues: values,
                direction: .higherIsMore,
                policy: policy,
                minimumScaleSpan: policy.minimumElevationSpanMeters,
                formatLower: { DisplayFormatter.formatElevation($0) },
                formatMedian: { DisplayFormatter.formatElevation($0) },
                formatUpper: { DisplayFormatter.formatElevation($0) },
                isCancelled: isCancelled
            )
            profile?.scaleBucketNanoseconds = HotspotProfileClock.nanoseconds(
                from: start,
                to: ContinuousClock.now
            )
            return result
        }
        return try finalizeProfile(
            mode: .correctedElevation,
            routePoints: routePoints,
            rawIntervals: raw,
            smoothedValues: values,
            direction: .higherIsMore,
            policy: policy,
            minimumScaleSpan: policy.minimumElevationSpanMeters,
            formatLower: { DisplayFormatter.formatElevation($0) },
            formatMedian: { DisplayFormatter.formatElevation($0) },
            formatUpper: { DisplayFormatter.formatElevation($0) },
            isCancelled: isCancelled
        )
    }

    // MARK: - Shared construction

    private struct RawInterval {
        let startPointIndex: Int
        let endPointIndex: Int
        let routeSegmentIndex: Int
        let startDistanceMeters: Double
        let endDistanceMeters: Double
        let metricValue: Double?
    }

    private func rawIntervals(
        routePoints: [RoutePoint],
        isCancelled: @Sendable () -> Bool,
        metric: (RoutePoint, RoutePoint, Int, Int) -> Double?
    ) throws -> [RawInterval] {
        guard routePoints.count >= 2 else { return [] }

        var result: [RawInterval] = []
        result.reserveCapacity(routePoints.count - 1)

        for i in 0..<(routePoints.count - 1) {
            if i % 512 == 0, isCancelled() { throw CancellationError() }

            let start = routePoints[i]
            let end = routePoints[i + 1]

            // Never form a metric interval across route segment boundaries.
            guard start.routeSegmentIndex == end.routeSegmentIndex else { continue }

            let startDistance = start.distanceFromStartMeters
            let endDistance = end.distanceFromStartMeters
            guard startDistance.isFinite, endDistance.isFinite else { continue }

            let value = metric(start, end, i, i + 1)
            let finiteValue: Double? = {
                guard let value, value.isFinite else { return nil }
                return value
            }()

            result.append(RawInterval(
                startPointIndex: i,
                endPointIndex: i + 1,
                routeSegmentIndex: start.routeSegmentIndex,
                startDistanceMeters: startDistance,
                endDistanceMeters: max(startDistance, endDistance),
                metricValue: finiteValue
            ))
        }
        return result
    }

    /// Distance-domain moving average within continuous valid runs of one segment.
    ///
    /// Uses a two-pointer window so work is O(n) per contiguous valid run, not O(n²).
    private func smoothDistanceDomain(
        rawValues: [Double?],
        intervals: [RawInterval],
        halfWindowMeters: Double,
        isCancelled: @Sendable () -> Bool
    ) throws -> [Double?] {
        guard rawValues.count == intervals.count else { return rawValues }
        guard halfWindowMeters > 0 else { return rawValues }

        var output: [Double?] = Array(repeating: nil, count: rawValues.count)

        // Process per continuous same-segment run so we never bridge gaps.
        var runStart = 0
        while runStart < intervals.count {
            if runStart % 256 == 0, isCancelled() { throw CancellationError() }

            let runEnd = continuousRunEnd(from: runStart, intervals: intervals)

            // Within the run, only smooth across contiguous valid samples;
            // break at nil so missing data remains missing.
            var validStart = runStart
            while validStart < runEnd {
                while validStart < runEnd, rawValues[validStart] == nil {
                    output[validStart] = nil
                    validStart += 1
                }
                guard validStart < runEnd else { break }

                var validEnd = validStart + 1
                while validEnd < runEnd, rawValues[validEnd] != nil {
                    validEnd += 1
                }

                try smoothValidStretch(
                    validStart..<validEnd, rawValues: rawValues, intervals: intervals,
                    halfWindowMeters: halfWindowMeters, isCancelled: isCancelled, output: &output
                )

                validStart = validEnd
            }

            runStart = runEnd
        }

        return output
    }

    /// The end of the continuous same-segment run that starts at `runStart`:
    /// each next interval stays in the segment and starts where the previous
    /// one ended.
    private func continuousRunEnd(from runStart: Int, intervals: [RawInterval]) -> Int {
        var runEnd = runStart + 1
        let segment = intervals[runStart].routeSegmentIndex
        while runEnd < intervals.count,
              intervals[runEnd].routeSegmentIndex == segment,
              intervals[runEnd].startPointIndex == intervals[runEnd - 1].endPointIndex {
            runEnd += 1
        }
        return runEnd
    }

    /// Triangular-window smoothing of one stretch of contiguous valid samples
    /// in the distance domain, written into `output`.
    private func smoothValidStretch(
        _ stretch: Range<Int>,
        rawValues: [Double?],
        intervals: [RawInterval],
        halfWindowMeters: Double,
        isCancelled: @Sendable () -> Bool,
        output: inout [Double?]
    ) throws {
        let validStart = stretch.lowerBound
        let validEnd = stretch.upperBound
        // Prefix sums make each triangular-window evaluation O(1)
        // after the two pointers advance. This remains linear even
        // when thousands of samples share nearly the same distance.
        let count = validEnd - validStart
        let distanceOrigin = midpoint(of: intervals[validStart])
        var distances = Array(repeating: 0.0, count: count)
        var values = Array(repeating: 0.0, count: count)
        var prefixDistance = Array(repeating: 0.0, count: count + 1)
        var prefixValue = Array(repeating: 0.0, count: count + 1)
        var prefixValueDistance = Array(repeating: 0.0, count: count + 1)

        for offset in 0..<count {
            let sourceIndex = validStart + offset
            let distance = midpoint(of: intervals[sourceIndex]) - distanceOrigin
            let value = rawValues[sourceIndex] ?? 0
            distances[offset] = distance
            values[offset] = value
            prefixDistance[offset + 1] = prefixDistance[offset] + distance
            prefixValue[offset + 1] = prefixValue[offset] + value
            prefixValueDistance[offset + 1] = prefixValueDistance[offset] + value * distance
        }

        var left = 0
        var right = 0
        for offset in 0..<count {
            let outputIndex = validStart + offset
            if outputIndex % 1024 == 0, isCancelled() { throw CancellationError() }

            let centerValue = values[offset]
            let centerDistance = distances[offset]
            let windowLow = centerDistance - halfWindowMeters
            let windowHigh = centerDistance + halfWindowMeters

            while left < offset, distances[left] < windowLow {
                left += 1
            }
            if right < offset { right = offset }
            while right + 1 < count, distances[right + 1] <= windowHigh {
                right += 1
            }

            let inverseWindow = 1.0 / max(halfWindowMeters, Double.leastNonzeroMagnitude)
            let leftEnd = offset + 1
            let leftCount = Double(leftEnd - left)
            let leftDistance = prefixDistance[leftEnd] - prefixDistance[left]
            let leftValue = prefixValue[leftEnd] - prefixValue[left]
            let leftValueDistance = prefixValueDistance[leftEnd] - prefixValueDistance[left]
            var sum = (1 - centerDistance * inverseWindow) * leftValue
                + inverseWindow * leftValueDistance
            var weight = (1 - centerDistance * inverseWindow) * leftCount
                + inverseWindow * leftDistance

            if right > offset {
                let rightStart = offset + 1
                let rightEnd = right + 1
                let rightCount = Double(rightEnd - rightStart)
                let rightDistance = prefixDistance[rightEnd] - prefixDistance[rightStart]
                let rightValue = prefixValue[rightEnd] - prefixValue[rightStart]
                let rightValueDistance = prefixValueDistance[rightEnd] - prefixValueDistance[rightStart]
                sum += (1 + centerDistance * inverseWindow) * rightValue
                    - inverseWindow * rightValueDistance
                weight += (1 + centerDistance * inverseWindow) * rightCount
                    - inverseWindow * rightDistance
            }

            if weight > 1e-12, sum.isFinite {
                output[outputIndex] = sum / weight
            } else {
                output[outputIndex] = centerValue
            }
        }
    }

    private func midpoint(of interval: RawInterval) -> Double {
        (interval.startDistanceMeters + interval.endDistanceMeters) / 2
    }

    private func finalizeProfile(
        mode: WorkoutRouteColorMode,
        routePoints: [RoutePoint],
        rawIntervals: [RawInterval],
        smoothedValues: [Double?],
        direction: RouteMetricScaleDirection,
        policy: RouteMetricColorPolicy,
        minimumScaleSpan: Double = 0,
        formatLower: (Double) -> String,
        formatMedian: (Double) -> String,
        formatUpper: (Double) -> String,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        if isCancelled() { throw CancellationError() }

        guard smoothedValues.count == rawIntervals.count else {
            throw RouteMetricScaleBucketError.invalidInputContract
        }

        // Structural no-scale: interval count alone cannot satisfy the minimum
        // valid-interval policy. Skip the engine call and still report exact
        // valid coverage / count diagnostics from a single source-order scan.
        // This is not a numeric fallback — scale math remains exclusively in the engine.
        if rawIntervals.count < policy.minimumValidIntervalCount {
            return try finalizeStructurallyImpossibleScale(
                mode: mode,
                routePoints: routePoints,
                rawIntervals: rawIntervals,
                smoothedValues: smoothedValues,
                policy: policy,
                isCancelled: isCancelled
            )
        }

        var weightsMeters: [Double] = []
        weightsMeters.reserveCapacity(rawIntervals.count)
        for (index, raw) in rawIntervals.enumerated() {
            if index.isMultiple(of: policy.cancellationStride), isCancelled() {
                throw CancellationError()
            }
            weightsMeters.append(max(0, raw.endDistanceMeters - raw.startDistanceMeters))
        }

        // Pace and heart-rate: one engine scale/bucket call when a scale may
        // still exist. Corrected elevation intentionally uses the production
        // Swift numeric finalizer (mode-owned ownership; not an error fallback).
        let scaleValues: (lower: Double, median: Double, upper: Double)?
        let assignmentNormalized: [Double?]
        let assignmentBuckets: [Int?]
        let validCoverage: Double
        let validCount: Int
        let noDataCount: Int

        if mode == .correctedElevation {
            let swiftResult = try finalizeCorrectedElevationScaleBucketsInSwift(
                metricValues: smoothedValues,
                weightsMeters: weightsMeters,
                lowerQuantile: policy.lowerQuantile,
                upperQuantile: policy.upperQuantile,
                minimumScaleSpan: minimumScaleSpan,
                minimumValidIntervalCount: policy.minimumValidIntervalCount,
                bucketCount: policy.bucketCount,
                cancellationCheckStride: policy.cancellationStride,
                isCancelled: isCancelled
            )
            scaleValues = swiftResult.scale.map { ($0.lowerBound, $0.median, $0.upperBound) }
            assignmentNormalized = swiftResult.assignments.map(\.normalizedValue)
            assignmentBuckets = swiftResult.assignments.map(\.bucketIndex)
            validCoverage = swiftResult.validCoverageDistanceMeters
            validCount = swiftResult.validIntervalCount
            noDataCount = swiftResult.noDataIntervalCount
        } else {
            let numeric = try assignScaleBucketsInKernel(
                metricValues: smoothedValues,
                weightsMeters: weightsMeters,
                minimumScaleSpan: minimumScaleSpan,
                policy: policy,
                isCancelled: isCancelled
            )
            scaleValues = numeric.hasScale ? (numeric.lowerBound, numeric.median, numeric.upperBound) : nil
            assignmentNormalized = numeric.samples.map { $0.hasNormalizedValue == 0 ? nil : $0.normalizedValue }
            assignmentBuckets = numeric.samples.map { $0.hasNormalizedValue == 0 ? nil : Int($0.bucketIndex) }
            validCoverage = numeric.validCoverageDistanceMeters
            validCount = Int(numeric.validIntervalCount)
            noDataCount = Int(numeric.noDataIntervalCount)
        }

        let totalDistance = totalRouteDistance(routePoints)
        let scale = scaleValues.map { value in
            RouteMetricScale(
                lowerBound: value.lower,
                median: value.median,
                upperBound: value.upper,
                lowerLabel: formatLower(value.lower),
                medianLabel: formatMedian(value.median),
                upperLabel: formatUpper(value.upper),
                direction: direction
            )
        }

        var intervals: [RouteMetricInterval] = []
        intervals.reserveCapacity(rawIntervals.count)
        for (index, raw) in rawIntervals.enumerated() {
            if index % policy.cancellationStride == 0, isCancelled() {
                throw CancellationError()
            }
            let value = smoothedValues[index]
            let bucket = assignmentBuckets[index].map(RouteMetricColorBucket.level) ?? .noData

            intervals.append(RouteMetricInterval(
                startPointIndex: raw.startPointIndex,
                endPointIndex: raw.endPointIndex,
                routeSegmentIndex: raw.routeSegmentIndex,
                startDistanceMeters: raw.startDistanceMeters,
                endDistanceMeters: raw.endDistanceMeters,
                metricValue: value,
                normalizedValue: assignmentNormalized[index],
                bucket: bucket
            ))
        }

        let coverageFraction = totalDistance > 0
            ? min(1, max(0, validCoverage / totalDistance))
            : 0

        return RouteMetricProfile(
            mode: mode,
            intervals: intervals,
            scale: scale,
            validCoverageDistanceMeters: validCoverage,
            totalRouteDistanceMeters: totalDistance,
            diagnostics: RouteMetricDiagnostics(
                intervalCount: intervals.count,
                validIntervalCount: validCount,
                noDataIntervalCount: noDataCount,
                validCoverageFraction: coverageFraction,
                bucketCount: policy.bucketCount
            )
        )
    }

    /// Pace and heart-rate scale and buckets: one `RouteMetricScaleBuckets`
    /// kernel call, with cancellation checked while the samples are built and
    /// before and after the call.
    func assignScaleBucketsInKernel(
        metricValues: [Double?],
        weightsMeters: [Double],
        minimumScaleSpan: Double,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricScaleBucketResult {
        guard let minimumValidIntervalCount = UInt64(exactly: policy.minimumValidIntervalCount) else {
            throw RouteMetricScaleBucketError.invalidPolicy
        }
        // Refuse an oversized interval set before the sample buffer is built.
        guard metricValues.count <= EngineRouteLimits.maxRouteInputSamples else {
            throw RouteMetricScaleBucketError.resourceLimit
        }
        let stride = max(1, policy.cancellationStride)
        var samples: [RouteMetricScaleBucketSample] = []
        samples.reserveCapacity(metricValues.count)
        for (index, metric) in metricValues.enumerated() {
            if index.isMultiple(of: stride), isCancelled() { throw CancellationError() }
            samples.append(RouteMetricScaleBucketSample(
                metricValue: metric ?? 0, weightMeters: weightsMeters[index], hasMetricValue: metric == nil ? 0 : 1
            ))
        }
        let kernelPolicy = RouteMetricScaleBucketPolicy(
            lowerQuantile: policy.lowerQuantile, upperQuantile: policy.upperQuantile,
            minimumScaleSpan: minimumScaleSpan, minimumValidIntervalCount: minimumValidIntervalCount,
            bucketCount: Int64(policy.bucketCount)
        )
        if isCancelled() { throw CancellationError() }
        let result = try RouteMetricScaleBuckets.assign(samples: samples.span, policy: kernelPolicy)
        if isCancelled() { throw CancellationError() }
        return result
    }

    /// Mode-owned Swift numeric finalization for corrected elevation only.
    private func finalizeCorrectedElevationScaleBucketsInSwift(
        metricValues: [Double?],
        weightsMeters: [Double],
        lowerQuantile: Double,
        upperQuantile: Double,
        minimumScaleSpan: Double,
        minimumValidIntervalCount: Int,
        bucketCount: Int,
        cancellationCheckStride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricScaleBucketSwiftFinalizer.Result {
        try RouteMetricScaleBucketSwiftFinalizer.assign(
            metricValues: metricValues,
            weightsMeters: weightsMeters,
            lowerQuantile: lowerQuantile,
            upperQuantile: upperQuantile,
            minimumScaleSpan: minimumScaleSpan,
            minimumValidIntervalCount: minimumValidIntervalCount,
            bucketCount: bucketCount,
            cancellationCheckStride: cancellationCheckStride,
            isCancelled: isCancelled
        )
    }

    /// Build a no-scale profile when interval count alone makes a scale
    /// impossible (`rawIntervals.count < minimumValidIntervalCount`).
    private func finalizeStructurallyImpossibleScale(
        mode: WorkoutRouteColorMode,
        routePoints: [RoutePoint],
        rawIntervals: [RawInterval],
        smoothedValues: [Double?],
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        var intervals: [RouteMetricInterval] = []
        intervals.reserveCapacity(rawIntervals.count)
        var validCount = 0
        var validCoverage = 0.0
        for (index, raw) in rawIntervals.enumerated() {
            if index.isMultiple(of: policy.cancellationStride), isCancelled() {
                throw CancellationError()
            }
            let weight = max(0, raw.endDistanceMeters - raw.startDistanceMeters)
            let value = smoothedValues[index]
            if let value, value.isFinite, weight > 0 {
                validCount += 1
                validCoverage += weight
            }
            intervals.append(RouteMetricInterval(
                startPointIndex: raw.startPointIndex,
                endPointIndex: raw.endPointIndex,
                routeSegmentIndex: raw.routeSegmentIndex,
                startDistanceMeters: raw.startDistanceMeters,
                endDistanceMeters: raw.endDistanceMeters,
                metricValue: value,
                normalizedValue: nil,
                bucket: .noData
            ))
        }

        let totalDistance = totalRouteDistance(routePoints)
        let coverageFraction = totalDistance > 0
            ? min(1, max(0, validCoverage / totalDistance))
            : 0

        return RouteMetricProfile(
            mode: mode,
            intervals: intervals,
            scale: nil,
            validCoverageDistanceMeters: validCoverage,
            totalRouteDistanceMeters: totalDistance,
            diagnostics: RouteMetricDiagnostics(
                intervalCount: intervals.count,
                validIntervalCount: validCount,
                noDataIntervalCount: intervals.count,
                validCoverageFraction: coverageFraction,
                bucketCount: policy.bucketCount
            )
        )
    }

    /// Normalize raw metric into `0...1` with explicit direction handling.
    ///
    /// Pace (lowerIsBetter): lower seconds → 0 (fast end of legend).
    /// HR / elevation (higherIsMore): lower → 0, higher → 1.
    public func normalize(value: Double, scale: RouteMetricScale) -> Double {
        guard value.isFinite else { return 0.5 }
        let lower = scale.lowerBound
        let upper = scale.upperBound
        let span = upper - lower
        guard span.isFinite, abs(span) > 1e-12 else { return 0.5 }

        // Both directions store lowerBound as the palette-start (normalized 0)
        // quantile: fast pace / low HR / low elevation. Direction is retained for
        // legend wording only.
        let clamped = min(max(value, min(lower, upper)), max(lower, upper))
        let t = (clamped - lower) / span
        return min(1, max(0, t))
    }

    public func bucketIndex(normalized: Double, bucketCount: Int) -> Int {
        let count = max(2, bucketCount)
        let clamped = min(1, max(0, normalized))
        if clamped >= 1 { return count - 1 }
        return min(count - 1, Int(clamped * Double(count)))
    }

    // MARK: - Helpers

    private func validatedHR(_ value: Double?, policy: RouteMetricColorPolicy) -> Double? {
        guard let value,
              value.isFinite,
              policy.validHeartRateRange.contains(value),
              MetricValidation.isValidHeartRate(value)
        else { return nil }
        return value
    }

    private func validatedPower(_ value: Double?, policy: RouteMetricColorPolicy) -> Double? {
        guard let value,
              value.isFinite,
              policy.validPowerRange.contains(value),
              MetricValidation.isValidPower(value)
        else { return nil }
        return value
    }

    private func correctedAltitude(
        at index: Int,
        point: RoutePoint,
        profile: ElevationProfile,
        samplesByPointID: [UUID: ElevationProfileSample]
    ) -> Double? {
        if profile.samples.indices.contains(index),
           let altitude = alignedCorrectedAltitude(
               sample: profile.samples[index],
               point: point
           ) {
            return altitude
        }

        // A caller's route points need not match the elevation profile array
        // index for index (for example, a filtered subset). Fall back to
        // identity-based alignment.
        guard let sample = samplesByPointID[point.id] else { return nil }
        return alignedCorrectedAltitude(sample: sample, point: point)
    }

    private func alignedCorrectedAltitude(
        sample: ElevationProfileSample,
        point: RoutePoint
    ) -> Double? {
        guard sample.routePointID == point.id,
              sample.distanceFromStartMeters == point.distanceFromStartMeters,
              sample.routeSegmentIndex == point.routeSegmentIndex,
              let altitude = sample.correctedAltitudeMeters,
              altitude.isFinite
        else {
            return nil
        }
        return altitude
    }

    private func totalRouteDistance(_ points: [RoutePoint]) -> Double {
        guard let last = points.last, last.distanceFromStartMeters.isFinite else { return 0 }
        return max(0, last.distanceFromStartMeters)
    }

    private func isModeEnabled(
        profile: RouteMetricProfile,
        policy: RouteMetricColorPolicy,
        coverageFloor: Double
    ) -> Bool {
        guard profile.scale != nil else { return false }
        guard profile.diagnostics.validIntervalCount >= policy.minimumValidIntervalCount else {
            return false
        }
        return profile.validCoverageFraction + 1e-12 >= coverageFloor
    }
}
