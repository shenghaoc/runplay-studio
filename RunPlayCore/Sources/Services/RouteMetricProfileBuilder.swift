import Accelerate
import Foundation

/// Builds a deterministic route metric profile for native map coloring.
///
/// Single source of truth for pace, heart-rate, power, and corrected-elevation
/// interval semantics. Other code must not recompute metrics independently.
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
        if isCancelled() { throw CancellationError() }
        let timeline = context.timeline
        switch mode {
        case .solid:
            return solidProfile(routePoints: routePoints, policy: policy)
        case .pace:
            return try metricProfile(
                mode: mode, routePoints: routePoints, policy: policy,
                smoothingHalfWindowMeters: policy.paceSmoothingHalfWindowMeters,
                direction: .lowerIsBetter,
                format: { DisplayFormatter.formatPace($0) },
                isCancelled: isCancelled
            ) { _, _, startIndex, endIndex in
                Self.paceMetric(
                    startIndex: startIndex, endIndex: endIndex, routePoints: routePoints, timeline: timeline,
                    policy: policy
                )
            }
        case .heartRate:
            let range = policy.validHeartRateRange
            return try metricProfile(
                mode: mode, routePoints: routePoints, policy: policy,
                smoothingHalfWindowMeters: policy.heartRateSmoothingHalfWindowMeters,
                format: { DisplayFormatter.formatHeartRate($0) },
                isCancelled: isCancelled
            ) { start, end, startIndex, endIndex in
                Self.endpointMean(
                    start.heartRateBPM, end.heartRateBPM,
                    isValid: { range.contains($0) && MetricValidation.isValidHeartRate($0) },
                    maximumGapSeconds: policy.maximumHeartRateEndpointGapSeconds,
                    elapsedGap: Self.elapsedGap(start, end, startIndex, endIndex, timeline: timeline)
                )
            }
        case .power:
            let range = policy.validPowerRange
            return try metricProfile(
                mode: mode, routePoints: routePoints, policy: policy,
                smoothingHalfWindowMeters: policy.powerSmoothingHalfWindowMeters,
                format: { DisplayFormatter.formatPower($0) },
                isCancelled: isCancelled
            ) { start, end, startIndex, endIndex in
                Self.endpointMean(
                    start.powerWatts, end.powerWatts,
                    isValid: { range.contains($0) && MetricValidation.isValidPower($0) },
                    maximumGapSeconds: policy.maximumPowerEndpointGapSeconds,
                    elapsedGap: Self.elapsedGap(start, end, startIndex, endIndex, timeline: timeline)
                )
            }
        case .correctedElevation:
            // Elevation is already corrected and smoothed in ElevationProfile,
            // so it is not smoothed again.
            let altitude = correctedAltitudeLookup(in: context.elevationProfile)
            return try metricProfile(
                mode: mode, routePoints: routePoints, policy: policy,
                smoothingHalfWindowMeters: 0,
                minimumScaleSpan: policy.minimumElevationSpanMeters,
                format: { DisplayFormatter.formatElevation($0) },
                isCancelled: isCancelled
            ) { start, end, startIndex, endIndex in
                guard let e1 = altitude(startIndex, start), let e2 = altitude(endIndex, end) else { return nil }
                return (e1 + e2) / 2
            }
        }
    }

    /// Build availability and all four metric profiles in one reusable probe.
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
                validIntervalCount: 0,
                noDataIntervalCount: 0
            )
        )
    }

    // MARK: - Metrics

    /// Active pace over one interval, or nil outside the valid pace range.
    private static func paceMetric(
        startIndex: Int,
        endIndex: Int,
        routePoints: [RoutePoint],
        timeline: WorkoutTimeline,
        policy: RouteMetricColorPolicy
    ) -> Double? {
        let distance = routePoints[endIndex].distanceFromStartMeters - routePoints[startIndex].distanceFromStartMeters
        guard distance > 0 else { return nil }

        let startActive = timeline.activeSeconds(atPointIndex: startIndex) ?? 0
        let endActive = timeline.activeSeconds(atPointIndex: endIndex) ?? 0
        let activeDelta = endActive - startActive
        guard activeDelta > 0, activeDelta.isFinite else { return nil }

        let pace = (activeDelta / distance) * 1000.0
        guard pace.isFinite,
              policy.validPaceRangeSecondsPerKm.contains(pace)
        else { return nil }
        return pace
    }

    /// The mean of the two endpoint readings of an interval, for heart rate
    /// and power. One valid reading alone counts when the endpoints are at
    /// most `maximumGapSeconds` apart.
    private static func endpointMean(
        _ startReading: Double?,
        _ endReading: Double?,
        isValid: (Double) -> Bool,
        maximumGapSeconds: Double,
        elapsedGap: @autoclosure () -> Double
    ) -> Double? {
        let first = startReading.flatMap { $0.isFinite && isValid($0) ? $0 : nil }
        let second = endReading.flatMap { $0.isFinite && isValid($0) ? $0 : nil }
        if let first, let second {
            return (first + second) / 2
        }

        guard let single = first ?? second else { return nil }
        let gap = elapsedGap()
        guard gap.isFinite, gap <= maximumGapSeconds else { return nil }
        return single
    }

    /// The elapsed time between the two endpoints of an interval.
    private static func elapsedGap(
        _ start: RoutePoint, _ end: RoutePoint, _ startIndex: Int, _ endIndex: Int, timeline: WorkoutTimeline
    ) -> Double {
        let startElapsed = timeline.elapsedSeconds(atPointIndex: startIndex) ?? start.elapsedSeconds
        let endElapsed = timeline.elapsedSeconds(atPointIndex: endIndex) ?? end.elapsedSeconds
        return abs(endElapsed - startElapsed)
    }

    /// Shared no-scale placeholder used when a probe cannot produce a power
    /// profile; keeps direct `RouteMetricProfileProbe` construction simple.
    public static let emptyPowerProfile = RouteMetricProfile(
        mode: .power,
        intervals: [],
        scale: nil,
        validCoverageDistanceMeters: 0,
        totalRouteDistanceMeters: 0,
        diagnostics: RouteMetricDiagnostics(
            validIntervalCount: 0,
            noDataIntervalCount: 0
        )
    )

    /// The corrected altitude of a route point, by index and point. Every
    /// altitude is nil without meaningful elevation.
    private func correctedAltitudeLookup(in elevation: ElevationProfile) -> (Int, RoutePoint) -> Double? {
        guard elevation.hasMeaningfulElevation else { return { _, _ in nil } }
        var samplesByPointID: [UUID: ElevationProfileSample] = [:]
        samplesByPointID.reserveCapacity(elevation.samples.count)
        for sample in elevation.samples {
            samplesByPointID[sample.routePointID] = sample
        }
        return { index, point in
            self.correctedAltitude(at: index, point: point, profile: elevation, samplesByPointID: samplesByPointID)
        }
    }

    // MARK: - Shared construction

    /// One metric profile: the metric of each interval, smoothed in the
    /// distance domain, then scaled and put into buckets.
    private func metricProfile(
        mode: WorkoutRouteColorMode,
        routePoints: [RoutePoint],
        policy: RouteMetricColorPolicy,
        smoothingHalfWindowMeters: Double,
        direction: RouteMetricScaleDirection = .higherIsMore,
        minimumScaleSpan: Double = 0,
        format: (Double) -> String,
        isCancelled: @Sendable () -> Bool,
        metric: (RoutePoint, RoutePoint, Int, Int) -> Double?
    ) throws -> RouteMetricProfile {
        let raw = try rawIntervals(routePoints: routePoints, isCancelled: isCancelled, metric: metric)
        let smoothed = try smoothDistanceDomain(
            rawValues: raw.map(\.metricValue),
            intervals: raw,
            halfWindowMeters: smoothingHalfWindowMeters,
            isCancelled: isCancelled
        )
        return try finalizeProfile(
            mode: mode,
            routePoints: routePoints,
            rawIntervals: raw,
            smoothedValues: smoothed,
            direction: direction,
            policy: policy,
            minimumScaleSpan: minimumScaleSpan,
            format: format,
            isCancelled: isCancelled
        )
    }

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
        let distances = intervals[stretch].map { midpoint(of: $0) - distanceOrigin }
        let values = rawValues[stretch].map { $0 ?? 0 }
        let prefixDistance = vDSP.prefixSums(distances)
        let prefixValue = vDSP.prefixSums(values)
        let prefixValueDistance = vDSP.prefixSums(vDSP.multiply(values, distances))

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
        minimumScaleSpan: Double,
        format: (Double) -> String,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        if isCancelled() { throw CancellationError() }

        guard smoothedValues.count == rawIntervals.count else {
            throw RouteMetricScaleBucketError.invalidInputContract
        }

        // Structural no-scale: interval count alone cannot satisfy the minimum
        // valid-interval policy. Skip the scale step and still report exact
        // valid coverage / count diagnostics from a single source-order scan.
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

        let assigned = try RouteMetricScaleBuckets.assign(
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
        let validCoverage = assigned.validCoverageDistanceMeters

        let totalDistance = totalRouteDistance(routePoints)
        let scale = assigned.scale.map { value in
            RouteMetricScale(
                lowerBound: value.lowerBound,
                median: value.median,
                upperBound: value.upperBound,
                lowerLabel: format(value.lowerBound),
                medianLabel: format(value.median),
                upperLabel: format(value.upperBound),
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
            let assignment = assigned.assignments[index]
            let bucket = assignment.bucketIndex.map(RouteMetricColorBucket.level) ?? .noData

            intervals.append(RouteMetricInterval(
                startPointIndex: raw.startPointIndex,
                endPointIndex: raw.endPointIndex,
                routeSegmentIndex: raw.routeSegmentIndex,
                startDistanceMeters: raw.startDistanceMeters,
                endDistanceMeters: raw.endDistanceMeters,
                metricValue: value,
                normalizedValue: assignment.normalizedValue,
                bucket: bucket
            ))
        }

        return RouteMetricProfile(
            mode: mode,
            intervals: intervals,
            scale: scale,
            validCoverageDistanceMeters: validCoverage,
            totalRouteDistanceMeters: totalDistance,
            diagnostics: RouteMetricDiagnostics(
                validIntervalCount: assigned.validIntervalCount,
                noDataIntervalCount: assigned.noDataIntervalCount
            )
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
        return RouteMetricProfile(
            mode: mode,
            intervals: intervals,
            scale: nil,
            validCoverageDistanceMeters: validCoverage,
            totalRouteDistanceMeters: totalDistance,
            diagnostics: RouteMetricDiagnostics(
                validIntervalCount: validCount,
                noDataIntervalCount: intervals.count
            )
        )
    }

    // MARK: - Helpers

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
