import Foundation

/// The kernels' safety ceiling on route samples per call.
///
/// This is not a product limit and must not be used as one: Core bounds
/// supported workout size with `WorkoutImportResourceLimits`. The ceiling
/// stays 25% above that product limit, so a route Core accepts never fails a
/// kernel's size check.
enum RouteLimits {
    static let maxRouteInputSamples = 1_250_000
}

extension RouteQualityPolicy {
    /// Whether the fields that the route-quality kernel reads are finite and in range.
    fileprivate var hasValidGeometryValues: Bool {
        hasFiniteGeometryValues && hasGeometryValuesInRange
    }

    private var hasFiniteGeometryValues: Bool {
        maximumPlausibleRunningSpeedMetersPerSecond.isFinite && maximumUsefulHorizontalAccuracyMeters.isFinite
            && coordinateSpikeMinimumExcessDistanceMeters.isFinite && coordinateSpikeMinimumDistortionRatio.isFinite
            && poorAccuracyEvidenceMultiplier.isFinite && implicitGapMinimumDistanceMeters.isFinite
            && implicitGapMinimumTimeIntervalSeconds.isFinite && implicitGapMinimumTimeDiscontinuityRatio.isFinite
            && relocatedClusterMaximumStepMeters.isFinite
    }

    private var hasGeometryValuesInRange: Bool {
        maximumPlausibleRunningSpeedMetersPerSecond >= 0 && maximumUsefulHorizontalAccuracyMeters >= 0
            && coordinateSpikeMinimumExcessDistanceMeters >= 0
            && implicitGapMinimumDistanceMeters >= 0 && implicitGapMinimumTimeIntervalSeconds >= 0
            && relocatedClusterMaximumStepMeters >= 0
            && coordinateSpikeMinimumDistortionRatio >= 1 && implicitGapMinimumTimeDiscontinuityRatio >= 1
            && poorAccuracyEvidenceMultiplier >= 0 && poorAccuracyEvidenceMultiplier <= 1
            && relocatedClusterConfirmationPointCount >= 2
    }
}

struct RouteQualityOutput {
    fileprivate(set) var normalizedSegmentIndex = 0
    fileprivate(set) var normalizedDistance: Double = 0
    fileprivate(set) var distanceSource: RouteDistanceSource = .coordinateDerived
    fileprivate(set) var retained = true
    fileprivate(set) var rejected = false
    fileprivate(set) var inferredBoundary = false

    fileprivate init() {}
}

struct RouteQualityKernelResult {
    let samples: [RouteQualityOutput]
    let retainedCount: Int
    let discardedCount: Int
    let inferredGapCount: Int
    let segmentCount: Int
    let distanceSource: RouteDistanceSource
    let totalDistance: Double
}

/// Optional metre-distance seam for kernel tests. Production leaves the
/// `distanceMeters` argument nil so the kernel calls `GeoDistance` directly;
/// kernel tests inject a spherical haversine so their fixture metre values do
/// not depend on Core Location.
typealias RouteDistanceMeasure = (Double, Double, Double, Double) -> Double

enum RouteQualityError: Error, Equatable {
    case invalidPolicy
    case invalidInputContract
    case resourceLimit
}

enum RouteQuality {
    static func process(
        _ samples: borrowing Span<RoutePoint>,
        policy: RouteQualityPolicy,
        distancePolicy: RouteDistancePolicy,
        distanceMeters: RouteDistanceMeasure? = nil
    ) throws(RouteQualityError) -> RouteQualityKernelResult {
        guard samples.count <= RouteLimits.maxRouteInputSamples else { throw .resourceLimit }
        if samples.count == 0 {
            return RouteQualityKernelResult(
                samples: [], retainedCount: 0, discardedCount: 0, inferredGapCount: 0,
                segmentCount: 0, distanceSource: .coordinateDerived, totalDistance: 0
            )
        }
        guard policy.hasValidGeometryValues else { throw .invalidPolicy }
        guard validateInput(samples) else { throw .invalidInputContract }
        return processValidated(samples, policy, distancePolicy, distanceMeters ?? geodeticDistance)
    }

    /// Production distance: Core Location on the WGS-84 ellipsoid.
    private static func geodeticDistance(
        _ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double
    ) -> Double {
        GeoDistance.distanceMeters(fromLat: lat1, lon: lon1, toLat: lat2, lon: lon2)
    }

    private static func processValidated(
        _ samples: borrowing Span<RoutePoint>, _ policy: RouteQualityPolicy,
        _ distancePolicy: RouteDistancePolicy, _ measure: RouteDistanceMeasure
    ) -> RouteQualityKernelResult {
        var output = [RouteQualityOutput](repeating: RouteQualityOutput(), count: samples.count)
        var discarded = 0
        var retained = 0
        let inferredGaps: Int
        let segments: Int
        let normalization: (source: RouteDistanceSource, distance: Double)
        do {
            // One exclusive window; no array copy-on-write checks in the geometry passes.
            var workspace = output.mutableSpan
            markCandidates(samples, &workspace, policy, measure)
            for index in 0..<workspace.count {
                let entry = workspace[index]
                if entry.retained { retained += 1 }
                if entry.rejected { discarded += 1 }
            }
            inferredGaps = inferGaps(samples, &workspace, policy, measure)
            segments = compactSegments(samples, &workspace)
            normalization = normalizeDistances(samples, &workspace, distancePolicy, segments, measure)
        }
        return RouteQualityKernelResult(
            samples: output, retainedCount: retained, discardedCount: discarded,
            inferredGapCount: inferredGaps, segmentCount: segments,
            distanceSource: normalization.source, totalDistance: normalization.distance
        )
    }

    private static func validateInput(_ samples: borrowing Span<RoutePoint>) -> Bool {
        var expectedSegment = 0
        var previousElapsed = -Double.infinity
        var previousSegment = -1
        for index in 0..<samples.count {
            let sample = samples[index]
            guard hasValidFixAndTime(sample, previousElapsed: previousElapsed) else { return false }
            previousElapsed = sample.elapsedSeconds
            let segment = sample.routeSegmentIndex
            guard segment >= 0 else { return false }
            if index == 0 {
                guard segment == 0 else { return false }
                previousSegment = 0
                expectedSegment = 0
                continue // The first point's optional accuracy is not checked.
            }
            guard continuesSegments(segment, previous: &previousSegment, expected: &expectedSegment) else {
                return false
            }
            if let accuracy = sample.horizontalAccuracy, !accuracy.isFinite || accuracy < 0 {
                return false
            }
        }
        return true
    }

    /// A valid coordinate, finite times, and an elapsed time that does not go back.
    @inline(__always)
    private static func hasValidFixAndTime(_ sample: RoutePoint, previousElapsed: Double) -> Bool {
        guard GeoDistance.isValidCoordinate(lat: sample.latitude, lon: sample.longitude),
              sample.timestamp.timeIntervalSinceReferenceDate.isFinite,
              sample.elapsedSeconds.isFinite,
              sample.elapsedSeconds >= 0,
              sample.elapsedSeconds >= previousElapsed
        else { return false }
        return true
    }

    /// Whether `segment` stays in the previous segment or starts the next one;
    /// records it as the previous segment when it does.
    @inline(__always)
    private static func continuesSegments(_ segment: Int, previous: inout Int, expected: inout Int) -> Bool {
        guard segment >= previous else { return false }
        if segment > previous {
            guard segment == previous + 1 else { return false }
            expected = segment
        } else if segment != expected {
            return false
        }
        previous = segment
        return true
    }

    private static func duration(_ first: RoutePoint, _ second: RoutePoint) -> Double {
        second.timestamp.timeIntervalSinceReferenceDate - first.timestamp.timeIntervalSinceReferenceDate
    }

    private static func distance(
        _ measure: RouteDistanceMeasure, _ first: RoutePoint, _ second: RoutePoint
    ) -> Double {
        measure(first.latitude, first.longitude, second.latitude, second.longitude)
    }

    private static func impliedSpeed(
        _ measure: RouteDistanceMeasure, _ first: RoutePoint, _ second: RoutePoint
    ) -> Double? {
        let interval = duration(first, second)
        guard interval.isFinite, interval > 0 else { return nil }
        let metres = distance(measure, first, second)
        guard metres.isFinite, metres >= 0 else { return nil }
        return metres / interval
    }

    private static func poorAccuracySupportsRejection(
        _ previous: RoutePoint, _ candidate: RoutePoint,
        _ next: RoutePoint, _ policy: RouteQualityPolicy
    ) -> Bool {
        guard let accuracy = candidate.horizontalAccuracy, accuracy > policy.maximumUsefulHorizontalAccuracyMeters else { return false }
        var anyNeighbour = false
        if let previous = previous.horizontalAccuracy {
            anyNeighbour = true
            guard previous <= policy.maximumUsefulHorizontalAccuracyMeters && previous < accuracy else { return false }
        }
        if let next = next.horizontalAccuracy {
            anyNeighbour = true
            guard next <= policy.maximumUsefulHorizontalAccuracyMeters && next < accuracy else { return false }
        }
        return anyNeighbour
    }

    /// Whether `candidate` is a spike: both of its legs are too fast for running, the
    /// bridge that skips it is not, and the detour is long and distorted enough.
    @inline(__always)
    private static func isSpikeCandidate(
        _ previous: RoutePoint, _ candidate: RoutePoint,
        _ next: RoutePoint, _ policy: RouteQualityPolicy, _ measure: RouteDistanceMeasure
    ) -> Bool {
        guard previous.routeSegmentIndex == candidate.routeSegmentIndex,
              candidate.routeSegmentIndex == next.routeSegmentIndex,
              let inbound = impliedSpeed(measure, previous, candidate), inbound > policy.maximumPlausibleRunningSpeedMetersPerSecond,
              let outbound = impliedSpeed(measure, candidate, next), outbound > policy.maximumPlausibleRunningSpeedMetersPerSecond,
              let bridge = impliedSpeed(measure, previous, next), bridge <= policy.maximumPlausibleRunningSpeedMetersPerSecond
        else { return false }
        let inboundDistance = distance(measure, previous, candidate)
        let outboundDistance = distance(measure, candidate, next)
        let bridgeDistance = distance(measure, previous, next)
        let pathDistance = inboundDistance + outboundDistance
        let distortion = pathDistance / max(1, bridgeDistance)
        let accuracySupports = poorAccuracySupportsRejection(previous, candidate, next, policy)
        let requiredExcess = policy.coordinateSpikeMinimumExcessDistanceMeters * (accuracySupports ? policy.poorAccuracyEvidenceMultiplier : 1)
        return pathDistance - bridgeDistance >= requiredExcess && distortion >= policy.coordinateSpikeMinimumDistortionRatio
    }

    private static func markCandidates(
        _ samples: borrowing Span<RoutePoint>, _ output: inout MutableSpan<RouteQualityOutput>,
        _ policy: RouteQualityPolicy, _ measure: RouteDistanceMeasure
    ) {
        guard samples.count >= 3 else { return }
        let interior = 1..<(samples.count - 1)
        for index in interior {
            if isSpikeCandidate(samples[index - 1], samples[index], samples[index + 1], policy, measure) {
                output[index].rejected = true
            }
        }
        // Preserve every candidate flag until the adjacency decisions are complete.
        for index in interior where output[index].rejected {
            if !output[index - 1].rejected && !output[index + 1].rejected {
                output[index].retained = false
            }
        }
        for index in interior where output[index].rejected && output[index].retained {
            output[index].rejected = false
        }
    }
}

extension RouteQuality {
    private static func confirmationEnd(
        _ output: borrowing Span<RouteQualityOutput>, start: Int, count: Int
    ) -> Int {
        var seen = 0
        for index in start..<output.count where output[index].retained {
            seen += 1
            if seen == count { return index + 1 }
        }
        return output.count + 1
    }

    private static func confirmsTimeDiscontinuity(
        _ interval: Double, _ samples: borrowing Span<RoutePoint>,
        _ output: borrowing Span<RouteQualityOutput>, start: Int, policy: RouteQualityPolicy
    ) -> Bool {
        guard interval.isFinite, interval > 0 else { return false }
        let end = confirmationEnd(output, start: start, count: policy.relocatedClusterConfirmationPointCount)
        guard end <= output.count else { return false }

        var longest = 0.0
        var previous = start
        for index in (start + 1)..<end where output[index].retained {
            let candidate = duration(samples[previous], samples[index])
            guard candidate.isFinite, candidate > 0 else { return false }
            longest = max(longest, candidate)
            previous = index
        }
        guard longest > 0 else { return false }
        return interval / longest >= policy.implicitGapMinimumTimeDiscontinuityRatio
    }

    private static func confirmsRelocatedCluster(
        _ samples: borrowing Span<RoutePoint>, _ output: borrowing Span<RouteQualityOutput>,
        start: Int, policy: RouteQualityPolicy, measure: RouteDistanceMeasure
    ) -> Bool {
        let end = confirmationEnd(output, start: start, count: policy.relocatedClusterConfirmationPointCount)
        guard end <= output.count else { return false }
        let segment = samples[start].routeSegmentIndex
        var retained = 0
        for index in start..<end where output[index].retained {
            retained += 1
            guard samples[index].routeSegmentIndex == segment else { return false }
        }
        guard retained >= 2 else { return false }
        var previousIndex = start
        for index in (start + 1)..<end where output[index].retained {
            let previous = samples[previousIndex]
            let current = samples[index]
            let step = distance(measure, previous, current)
            let interval = duration(previous, current)
            if interval.isFinite && interval > 0 {
                guard step / interval <= policy.maximumPlausibleRunningSpeedMetersPerSecond else { return false }
            } else if step > policy.relocatedClusterMaximumStepMeters {
                return false
            }
            previousIndex = index
        }
        return true
    }

    private static func inferGaps(
        _ samples: borrowing Span<RoutePoint>, _ output: inout MutableSpan<RouteQualityOutput>,
        _ policy: RouteQualityPolicy, _ measure: RouteDistanceMeasure
    ) -> Int {
        var retainedCount = 0
        for index in 0..<output.count where output[index].retained { retainedCount += 1 }
        // A confirmation count of `Int.max` wraps, not a trap; no cluster can then confirm a gap.
        guard retainedCount >= (policy.relocatedClusterConfirmationPointCount &+ 1) else { return 0 }

        var count = 0
        var previousIndex = samples.count
        for index in 0..<samples.count where output[index].retained {
            defer { previousIndex = index }
            guard previousIndex < samples.count else { continue }
            let previous = samples[previousIndex]
            let current = samples[index]
            guard previous.routeSegmentIndex == current.routeSegmentIndex else { continue }
            let jump = distance(measure, previous, current)
            guard jump >= policy.implicitGapMinimumDistanceMeters else { continue }
            let interval = duration(previous, current)
            let implausiblyFast = interval.isFinite && interval > 0 && jump / interval > policy.maximumPlausibleRunningSpeedMetersPerSecond
            let longDiscontinuity = interval.isFinite && interval >= policy.implicitGapMinimumTimeIntervalSeconds
                && confirmsTimeDiscontinuity(interval, samples, output.span, start: index, policy: policy)
            if (implausiblyFast || longDiscontinuity)
                && confirmsRelocatedCluster(samples, output.span, start: index, policy: policy, measure: measure)
            {
                output[index].inferredBoundary = true
                count += 1
            }
        }
        return count
    }

    private static func compactSegments(
        _ samples: borrowing Span<RoutePoint>, _ output: inout MutableSpan<RouteQualityOutput>
    ) -> Int {
        var outputSegment = -1
        var sourceSegment = Int.min
        for index in 0..<samples.count {
            if !output[index].retained {
                output[index].normalizedSegmentIndex = 0
                continue
            }
            let segment = samples[index].routeSegmentIndex
            if segment != sourceSegment || output[index].inferredBoundary {
                outputSegment += 1
                sourceSegment = segment
            }
            output[index].normalizedSegmentIndex = outputSegment
        }
        return Int(outputSegment + 1)
    }

    private struct SegmentScan {
        let end: Int
        let suppliedValid: Bool
    }

    private static func scanSegment(
        _ samples: borrowing Span<RoutePoint>, _ output: borrowing Span<RouteQualityOutput>,
        start: Int, segment: Int
    ) -> SegmentScan {
        var previous = -Double.infinity
        var valid = true
        var any = false
        var end = start
        for index in start..<samples.count where output[index].retained {
            if output[index].normalizedSegmentIndex != segment { break }
            end = index + 1
            any = true
            if !valid { continue }
            let distance = samples[index].distanceFromStartMeters
            if !distance.isFinite || distance < 0 || distance < previous {
                valid = false
                continue
            }
            previous = distance
        }
        return SegmentScan(end: end, suppliedValid: valid && any)
    }

    private static func nextRetained(_ output: borrowing Span<RouteQualityOutput>, from: Int) -> Int {
        for index in from..<output.count where output[index].retained { return index }
        return output.count
    }

    private static func everySegmentSupplied(
        _ samples: borrowing Span<RoutePoint>, _ output: borrowing Span<RouteQualityOutput>
    ) -> Bool {
        var index = nextRetained(output, from: 0)
        while index < samples.count {
            let scan = scanSegment(samples, output, start: index, segment: output[index].normalizedSegmentIndex)
            if !scan.suppliedValid { return false }
            index = nextRetained(output, from: scan.end)
        }
        return true
    }

    private static func normalizeDistances(
        _ samples: borrowing Span<RoutePoint>, _ output: inout MutableSpan<RouteQualityOutput>,
        _ policy: RouteDistancePolicy, _ segmentCount: Int, _ measure: RouteDistanceMeasure
    ) -> (source: RouteDistanceSource, distance: Double) {
        guard segmentCount > 0 else { return (.coordinateDerived, 0) }
        var suppliedCount = 0
        var cumulativeDistance = 0.0
        var allSegmentsValid = false
        if case .useSuppliedDistancesWhenValid = policy {
            allSegmentsValid = everySegmentSupplied(samples, output.span)
        }

        var first = nextRetained(output.span, from: 0)
        while first < samples.count {
            let scan = scanSegment(samples, output.span, start: first, segment: output[first].normalizedSegmentIndex)
            let useSupplied = usesSuppliedDistance(
                policy, allSegmentsValid: allSegmentsValid,
                sourceSegment: samples[first].routeSegmentIndex, suppliedValid: scan.suppliedValid
            )
            if useSupplied { suppliedCount += 1 }
            let source: RouteDistanceSource = useSupplied ? .deviceSupplied : .coordinateDerived
            let suppliedBase = samples[first].distanceFromStartMeters
            var previous = samples.count
            for index in first..<scan.end where output[index].retained {
                output[index].distanceSource = source
                if previous >= samples.count {
                    output[index].normalizedDistance = cumulativeDistance
                } else {
                    let previousDistance = output[previous].normalizedDistance
                    if useSupplied {
                        let relative = max(0, samples[index].distanceFromStartMeters - suppliedBase)
                        let candidate = cumulativeDistance + relative
                        output[index].normalizedDistance = max(previousDistance, candidate)
                    } else {
                        // validateInput already proved both retained coordinates valid.
                        let step = distance(measure, samples[previous], samples[index])
                        let addition = step.isFinite ? max(0, step) : 0
                        output[index].normalizedDistance = previousDistance + addition
                    }
                }
                previous = index
            }
            if previous < samples.count { cumulativeDistance = output[previous].normalizedDistance }
            first = nextRetained(output.span, from: scan.end)
        }

        return (routeDistanceSource(suppliedCount: suppliedCount, segmentCount: segmentCount), cumulativeDistance)
    }

    /// Whether a segment takes its distances from the supplied values under
    /// `policy`. `sourceSegment` is the segment index of its first point in
    /// the input.
    @inline(__always)
    private static func usesSuppliedDistance(
        _ policy: RouteDistancePolicy, allSegmentsValid: Bool, sourceSegment: Int, suppliedValid: Bool
    ) -> Bool {
        switch policy {
        case .computeFromCoordinates: false
        case .useSuppliedDistancesWhenValid: allSegmentsValid
        case .useSuppliedDistancesPerSegment: suppliedValid
        case .useSuppliedDistancesForSegments(let selected): selected.contains(sourceSegment) && suppliedValid
        }
    }

    /// The route's distance source from how many of its segments used supplied distances.
    private static func routeDistanceSource(suppliedCount: Int, segmentCount: Int) -> RouteDistanceSource {
        if suppliedCount == 0 {
            .coordinateDerived
        } else if suppliedCount == segmentCount {
            .deviceSupplied
        } else {
            .mixed
        }
    }
}
