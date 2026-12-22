import Foundation

/// One derived elevation sample aligned with a retained route point.
public struct ElevationProfileSample: Hashable, Sendable {
    public let routePointID: UUID
    public let distanceFromStartMeters: Double
    public let routeSegmentIndex: Int
    public let correctedAltitudeMeters: Double?
    public let sourceAltitudeWasRejected: Bool
    public let cumulativeAscentMeters: Double
    public let cumulativeDescentMeters: Double
    /// Whether the analysed source altitude is the point's DEM elevation
    /// rather than its recorded altitude. Where this changes between
    /// neighbouring samples a new elevation run starts.
    public let sourceAltitudeIsDEM: Bool

    public init(
        routePointID: UUID,
        distanceFromStartMeters: Double,
        routeSegmentIndex: Int,
        correctedAltitudeMeters: Double?,
        sourceAltitudeWasRejected: Bool,
        cumulativeAscentMeters: Double,
        cumulativeDescentMeters: Double,
        sourceAltitudeIsDEM: Bool = false
    ) {
        self.routePointID = routePointID
        self.distanceFromStartMeters = distanceFromStartMeters
        self.routeSegmentIndex = routeSegmentIndex
        self.correctedAltitudeMeters = correctedAltitudeMeters
        self.sourceAltitudeWasRejected = sourceAltitudeWasRejected
        self.cumulativeAscentMeters = cumulativeAscentMeters
        self.cumulativeDescentMeters = cumulativeDescentMeters
        self.sourceAltitudeIsDEM = sourceAltitudeIsDEM
    }
}

/// How many route points fed elevation analysis from each altitude source.
public struct ElevationSourceCounts: Hashable, Sendable {
    /// Points analysed at their DEM elevation.
    public var demPointCount: Int
    /// Points analysed at their recorded altitude, which is present.
    public var recordedPointCount: Int

    public init(demPointCount: Int = 0, recordedPointCount: Int = 0) {
        self.demPointCount = demPointCount
        self.recordedPointCount = recordedPointCount
    }
}

extension RoutePoint {
    /// The DEM elevation that elevation analysis reads in place of
    /// `altitudeMeters`. A non-finite stored value, which no correction
    /// writes, reads as absent so the recorded altitude applies.
    var analysisDEMAltitudeMeters: Double? {
        guard let demAltitudeMeters, demAltitudeMeters.isFinite else { return nil }
        return demAltitudeMeters
    }
}

/// Distance-domain elevation analysis aligned one-to-one with route points.
///
/// Finite source altitude remains on `RoutePoint`. Each point's source
/// altitude is its DEM elevation when it has one and its recorded altitude
/// otherwise; a switch between the two ends one continuous run and starts the
/// next, exactly as a route-segment boundary does, so the offset between two
/// sources is never counted as ascent or descent. This profile rejects only
/// analysis outliers, fills an isolated rejected sample from its two reliable
/// neighbours, smooths within continuous non-missing runs, and applies a
/// threshold-confirmed trend reversal algorithm for cumulative gain and loss.
public struct ElevationProfile: Sendable {
    public struct RangeChange: Hashable, Sendable {
        public let ascentMeters: Double
        public let descentMeters: Double
        public let signedChangeMeters: Double

        public init(ascentMeters: Double, descentMeters: Double, signedChangeMeters: Double) {
            self.ascentMeters = ascentMeters
            self.descentMeters = descentMeters
            self.signedChangeMeters = signedChangeMeters
        }
    }

    public let samples: [ElevationProfileSample]
    public let hasMeaningfulElevation: Bool
    public let totalAscentMeters: Double?
    public let totalDescentMeters: Double?
    /// Where the analysed altitudes came from. Zero in the empty profile a
    /// failed build falls back to.
    public let sourceCounts: ElevationSourceCounts

    private let distances: [Double]
    private let segmentIndexes: [Int]
    private let correctedAltitudes: [Double?]
    private let cumulativeAscent: [Double]
    private let cumulativeDescent: [Double]
    private let cumulativeSignedChange: [Double]
    private let reliableIntervalCounts: [Double]
    /// Each sample's altitude run, or nil outside every run.
    let runIdentifiers: [Int?]
    private let reliableRunIdentifiers: [Int?]

    public init(
        routePoints: [RoutePoint],
        policy: RouteQualityPolicy = .runningDefault
    ) {
        do {
            self = try Self.build(
                routePoints: routePoints,
                policy: policy,
                isCancelled: { false }
            ).profile
        } catch {
            self = Self.empty(alignedWith: routePoints)
        }
    }

    public func correctedAltitude(atPointIndex index: Int) -> Double? {
        guard correctedAltitudes.indices.contains(index) else { return nil }
        return correctedAltitudes[index]
    }

    public func sourceAltitudeWasRejected(atPointIndex index: Int) -> Bool {
        guard samples.indices.contains(index) else { return false }
        return samples[index].sourceAltitudeWasRejected
    }

    public func correctedAltitude(
        atDistance distance: Double,
        boundary role: WorkoutDistanceBoundaryRole = .rangeEnd
    ) -> Double? {
        guard let location = distanceLocation(at: distance, boundary: role) else { return nil }
        if location.before == location.after {
            return correctedAltitudes[location.before]
        }
        guard segmentIndexes[location.before] == segmentIndexes[location.after],
              runIdentifiers[location.before] != nil,
              runIdentifiers[location.before] == runIdentifiers[location.after],
              let before = correctedAltitudes[location.before],
              let after = correctedAltitudes[location.after]
        else {
            return nil
        }
        return Self.interpolate(before, after, location.fraction)
    }

    /// Threshold-confirmed ascent/descent and corrected signed change over a
    /// global cumulative-distance range. Multiple continuous route segments
    /// may contribute, but no interpolation or delta crosses a gap.
    public func change(from startDistance: Double, to endDistance: Double) -> RangeChange? {
        guard startDistance.isFinite,
              endDistance.isFinite,
              startDistance <= endDistance,
              let startAscent = sampled(cumulativeAscent, at: startDistance, boundary: .rangeStart),
              let endAscent = sampled(cumulativeAscent, at: endDistance, boundary: .rangeEnd),
              let startDescent = sampled(cumulativeDescent, at: startDistance, boundary: .rangeStart),
              let endDescent = sampled(cumulativeDescent, at: endDistance, boundary: .rangeEnd),
              let startSigned = sampled(cumulativeSignedChange, at: startDistance, boundary: .rangeStart),
              let endSigned = sampled(cumulativeSignedChange, at: endDistance, boundary: .rangeEnd),
              let startReliable = sampled(reliableIntervalCounts, at: startDistance, boundary: .rangeStart),
              let endReliable = sampled(reliableIntervalCounts, at: endDistance, boundary: .rangeEnd),
              endReliable > startReliable
        else {
            return nil
        }

        return RangeChange(
            ascentMeters: max(0, endAscent - startAscent),
            descentMeters: max(0, endDescent - startDescent),
            signedChangeMeters: endSigned - startSigned
        )
    }

    public func ascent(from startDistance: Double, to endDistance: Double) -> Double? {
        change(from: startDistance, to: endDistance)?.ascentMeters
    }

    public func descent(from startDistance: Double, to endDistance: Double) -> Double? {
        change(from: startDistance, to: endDistance)?.descentMeters
    }

    public func signedChange(from startDistance: Double, to endDistance: Double) -> Double? {
        change(from: startDistance, to: endDistance)?.signedChangeMeters
    }

    /// True only when both boundaries fall inside the same reliable elevation
    /// run. Notable climb/descent windows use this to avoid bridging gaps.
    public func hasContinuousReliableElevation(from startDistance: Double, to endDistance: Double) -> Bool {
        guard startDistance.isFinite,
              endDistance.isFinite,
              startDistance <= endDistance,
              let start = distanceLocation(at: startDistance, boundary: .rangeStart),
              let end = distanceLocation(at: endDistance, boundary: .rangeEnd),
              let startID = reliableRunIdentifier(for: start),
              let endID = reliableRunIdentifier(for: end)
        else {
            return false
        }
        return startID == endID
    }

    /// The distances covered by each reliable elevation run, in route order.
    var reliableDistanceRanges: [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var start = 0
        while start < reliableRunIdentifiers.count {
            var end = start + 1
            while end < reliableRunIdentifiers.count,
                  reliableRunIdentifiers[end] == reliableRunIdentifiers[start] {
                end += 1
            }
            if reliableRunIdentifiers[start] != nil, distances[start] < distances[end - 1] {
                ranges.append(distances[start]...distances[end - 1])
            }
            start = end
        }
        return ranges
    }

    // MARK: - Construction

    static func build(
        routePoints: [RoutePoint],
        policy: RouteQualityPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> (profile: ElevationProfile, rejectedAltitudeCount: Int) {
        guard !routePoints.isEmpty else {
            return (empty(alignedWith: []), 0)
        }

        // Complete multi-pass elevation construction runs in one kernel
        // call. Core retains UUIDs, public samples, distance queries, and
        // segment-detection snapshots.
        guard routePoints.count <= WorkoutImportResourceLimits.maxRoutePointCount else {
            throw ElevationProfileError.resourceLimit
        }
        let stride = max(1, policy.cancellationCheckStride)
        let inputs = try kernelInputs(routePoints, stride: stride, isCancelled: isCancelled)
        if isCancelled() { throw CancellationError() }
        let native = try ElevationProfileKernel.build(samples: inputs.span, policy: kernelPolicy(policy))
        if isCancelled() { throw CancellationError() }

        let count = routePoints.count
        var samples: [ElevationProfileSample] = []
        var distances: [Double] = []
        var segmentIndexes: [Int] = []
        var corrected: [Double?] = []
        var cumulativeAscent: [Double] = []
        var cumulativeDescent: [Double] = []
        var cumulativeSigned: [Double] = []
        var reliableIntervals: [Double] = []
        var runIDs: [Int?] = []
        var reliableRunIDs: [Int?] = []

        samples.reserveCapacity(count)
        distances.reserveCapacity(count)
        segmentIndexes.reserveCapacity(count)
        corrected.reserveCapacity(count)
        cumulativeAscent.reserveCapacity(count)
        cumulativeDescent.reserveCapacity(count)
        cumulativeSigned.reserveCapacity(count)
        reliableIntervals.reserveCapacity(count)
        runIDs.reserveCapacity(count)
        reliableRunIDs.reserveCapacity(count)

        var sourceCounts = ElevationSourceCounts()
        for index in routePoints.indices {
            if index.isMultiple(of: stride), isCancelled() {
                throw CancellationError()
            }
            let point = routePoints[index]
            let result = native.samples[index]
            let correctedAltitude = result.hasCorrectedAltitude ? result.correctedAltitudeMeters : nil
            // `kernelInputs` applies the same rule when it builds the kernel input.
            let sourceIsDEM = point.analysisDEMAltitudeMeters != nil
            if sourceIsDEM {
                sourceCounts.demPointCount += 1
            } else if point.altitudeMeters != nil {
                sourceCounts.recordedPointCount += 1
            }
            samples.append(ElevationProfileSample(
                routePointID: point.id,
                distanceFromStartMeters: point.distanceFromStartMeters,
                routeSegmentIndex: point.routeSegmentIndex,
                correctedAltitudeMeters: correctedAltitude,
                sourceAltitudeWasRejected: result.sourceAltitudeWasRejected,
                cumulativeAscentMeters: result.cumulativeAscentMeters,
                cumulativeDescentMeters: result.cumulativeDescentMeters,
                sourceAltitudeIsDEM: sourceIsDEM
            ))
            distances.append(point.distanceFromStartMeters)
            segmentIndexes.append(point.routeSegmentIndex)
            corrected.append(correctedAltitude)
            cumulativeAscent.append(result.cumulativeAscentMeters)
            cumulativeDescent.append(result.cumulativeDescentMeters)
            cumulativeSigned.append(result.cumulativeSignedChangeMeters)
            reliableIntervals.append(result.reliableIntervalCount)
            runIDs.append(result.runIdentifier >= 0 ? Int(result.runIdentifier) : nil)
            reliableRunIDs.append(result.reliableRunIdentifier >= 0 ? Int(result.reliableRunIdentifier) : nil)
        }

        let profile = ElevationProfile(
            samples: samples,
            hasMeaningfulElevation: native.hasMeaningfulElevation,
            totalAscentMeters: native.hasMeaningfulElevation ? native.totalAscentMeters : nil,
            totalDescentMeters: native.hasMeaningfulElevation ? native.totalDescentMeters : nil,
            sourceCounts: sourceCounts,
            distances: distances,
            segmentIndexes: segmentIndexes,
            correctedAltitudes: corrected,
            cumulativeAscent: cumulativeAscent,
            cumulativeDescent: cumulativeDescent,
            cumulativeSignedChange: cumulativeSigned,
            reliableIntervalCounts: reliableIntervals,
            runIdentifiers: runIDs,
            reliableRunIdentifiers: reliableRunIDs
        )
        return (profile, native.rejectedAltitudeCount)
    }

    /// One kernel input per route point. Continuity groups are compact
    /// 0-based and increase by one at each route-segment boundary and at
    /// each switch between DEM and recorded altitude.
    private static func kernelInputs(
        _ routePoints: [RoutePoint], stride: Int, isCancelled: @Sendable () -> Bool
    ) throws -> [ElevationProfileInput] {
        var samples = [ElevationProfileInput]()
        samples.reserveCapacity(routePoints.count)

        var compactGroup: Int32 = 0
        var previousRouteSegment: Int?
        var previousUsesDEM = false

        for (index, point) in routePoints.enumerated() {
            if index.isMultiple(of: stride), isCancelled() {
                throw CancellationError()
            }

            let segment = point.routeSegmentIndex
            let demAltitude = point.analysisDEMAltitudeMeters
            let usesDEM = demAltitude != nil
            if let previous = previousRouteSegment,
               segment != previous || usesDEM != previousUsesDEM {
                // A switch between DEM and recorded altitude starts a new
                // group, like a route-segment boundary, so no spike test,
                // interpolation, smoothing window or gain/loss interval spans
                // the offset between two altitude sources.
                compactGroup += 1
            }
            previousRouteSegment = segment
            previousUsesDEM = usesDEM

            let altitude = demAltitude ?? point.altitudeMeters
            samples.append(ElevationProfileInput(
                distanceMeters: point.distanceFromStartMeters,
                altitudeMeters: altitude ?? 0,
                continuityGroup: compactGroup,
                hasAltitude: altitude == nil ? 0 : 1
            ))
        }
        return samples
    }

    private static func kernelPolicy(_ policy: RouteQualityPolicy) -> ElevationProfilePolicy {
        ElevationProfilePolicy(
            plausibleAltitudeMinimumMeters: policy.plausibleAltitudeRangeMeters.lowerBound,
            plausibleAltitudeMaximumMeters: policy.plausibleAltitudeRangeMeters.upperBound,
            spikeMinimumDeviationMeters: policy.altitudeSpikeMinimumDeviationMeters,
            shortExcursionMinimumDeviationMeters: policy.altitudeShortExcursionMinimumDeviationMeters,
            shortExcursionMaximumSampleCount: UInt64(max(0, policy.altitudeShortExcursionMaximumSampleCount)),
            spikeMaximumNeighborDifferenceMeters: policy.altitudeSpikeMaximumNeighborDifferenceMeters,
            spikeMaximumHorizontalSpanMeters: policy.altitudeSpikeMaximumHorizontalSpanMeters,
            smoothingRadiusMeters: policy.elevationSmoothingRadiusMeters,
            minimumReliableSampleCount: UInt64(max(0, policy.minimumReliableAltitudeSampleCount)),
            gainLossDeadbandMeters: policy.elevationGainLossDeadbandMeters
        )
    }

    private init(
        samples: [ElevationProfileSample],
        hasMeaningfulElevation: Bool,
        totalAscentMeters: Double?,
        totalDescentMeters: Double?,
        sourceCounts: ElevationSourceCounts,
        distances: [Double],
        segmentIndexes: [Int],
        correctedAltitudes: [Double?],
        cumulativeAscent: [Double],
        cumulativeDescent: [Double],
        cumulativeSignedChange: [Double],
        reliableIntervalCounts: [Double],
        runIdentifiers: [Int?],
        reliableRunIdentifiers: [Int?]
    ) {
        self.samples = samples
        self.hasMeaningfulElevation = hasMeaningfulElevation
        self.totalAscentMeters = totalAscentMeters
        self.totalDescentMeters = totalDescentMeters
        self.sourceCounts = sourceCounts
        self.distances = distances
        self.segmentIndexes = segmentIndexes
        self.correctedAltitudes = correctedAltitudes
        self.cumulativeAscent = cumulativeAscent
        self.cumulativeDescent = cumulativeDescent
        self.cumulativeSignedChange = cumulativeSignedChange
        self.reliableIntervalCounts = reliableIntervalCounts
        self.runIdentifiers = runIdentifiers
        self.reliableRunIdentifiers = reliableRunIdentifiers
    }

    private static func empty(alignedWith points: [RoutePoint]) -> ElevationProfile {
        let count = points.count
        // ⚡ Bolt: Inline array building avoids multiple O(N) array allocations from .map(\.property).
        var samples: [ElevationProfileSample] = []
        var distances: [Double] = []
        var segmentIndexes: [Int] = []
        samples.reserveCapacity(count)
        distances.reserveCapacity(count)
        segmentIndexes.reserveCapacity(count)

        for point in points {
            samples.append(ElevationProfileSample(
                routePointID: point.id,
                distanceFromStartMeters: point.distanceFromStartMeters,
                routeSegmentIndex: point.routeSegmentIndex,
                correctedAltitudeMeters: nil,
                sourceAltitudeWasRejected: false,
                cumulativeAscentMeters: 0,
                cumulativeDescentMeters: 0
            ))
            distances.append(point.distanceFromStartMeters)
            segmentIndexes.append(point.routeSegmentIndex)
        }

        return ElevationProfile(
            samples: samples,
            hasMeaningfulElevation: false,
            totalAscentMeters: nil,
            totalDescentMeters: nil,
            sourceCounts: ElevationSourceCounts(),
            distances: distances,
            segmentIndexes: segmentIndexes,
            correctedAltitudes: Array(repeating: nil, count: count),
            cumulativeAscent: Array(repeating: 0, count: count),
            cumulativeDescent: Array(repeating: 0, count: count),
            cumulativeSignedChange: Array(repeating: 0, count: count),
            reliableIntervalCounts: Array(repeating: 0, count: count),
            runIdentifiers: Array(repeating: nil, count: count),
            reliableRunIdentifiers: Array(repeating: nil, count: count)
        )
    }

    // MARK: - Distance lookup

    private struct DistanceLocation {
        let before: Int
        let after: Int
        let fraction: Double
    }

    private func distanceLocation(
        at requestedDistance: Double,
        boundary role: WorkoutDistanceBoundaryRole
    ) -> DistanceLocation? {
        guard requestedDistance.isFinite, !distances.isEmpty else { return nil }
        let distance = min(max(requestedDistance, distances[0]), distances[distances.count - 1])
        let firstAtOrAfter = lowerBound(distance)

        if firstAtOrAfter < distances.count, distances[firstAtOrAfter] == distance {
            let last = upperBound(distance) - 1
            let selected = role == .rangeStart ? last : firstAtOrAfter
            return DistanceLocation(before: selected, after: selected, fraction: 0)
        }

        guard firstAtOrAfter > 0, firstAtOrAfter < distances.count else {
            let selected = firstAtOrAfter == 0 ? 0 : distances.count - 1
            return DistanceLocation(before: selected, after: selected, fraction: 0)
        }
        let before = firstAtOrAfter - 1
        let after = firstAtOrAfter
        let span = distances[after] - distances[before]
        guard span > 0 else {
            let selected = role == .rangeStart ? after : before
            return DistanceLocation(before: selected, after: selected, fraction: 0)
        }
        return DistanceLocation(
            before: before,
            after: after,
            fraction: min(1, max(0, (distance - distances[before]) / span))
        )
    }

    private func sampled(
        _ values: [Double],
        at distance: Double,
        boundary role: WorkoutDistanceBoundaryRole
    ) -> Double? {
        guard let location = distanceLocation(at: distance, boundary: role),
              values.indices.contains(location.before),
              values.indices.contains(location.after)
        else {
            return nil
        }
        if location.before == location.after {
            return values[location.before]
        }
        if segmentIndexes[location.before] != segmentIndexes[location.after] {
            return role == .rangeStart ? values[location.after] : values[location.before]
        }
        return Self.interpolate(values[location.before], values[location.after], location.fraction)
    }

    private func reliableRunIdentifier(for location: DistanceLocation) -> Int? {
        if location.before == location.after {
            return reliableRunIdentifiers[location.before]
        }
        guard reliableRunIdentifiers[location.before] != nil,
              reliableRunIdentifiers[location.before] == reliableRunIdentifiers[location.after]
        else {
            return nil
        }
        return reliableRunIdentifiers[location.before]
    }

    private func lowerBound(_ value: Double) -> Int {
        var low = 0
        var high = distances.count
        while low < high {
            let mid = low + (high - low) / 2
            if distances[mid] < value {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private func upperBound(_ value: Double) -> Int {
        var low = 0
        var high = distances.count
        while low < high {
            let mid = low + (high - low) / 2
            if distances[mid] <= value {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func interpolate(_ first: Double, _ second: Double, _ fraction: Double) -> Double {
        first + ((second - first) * fraction)
    }

    // MARK: - Segment-detection snapshot

    /// Lightweight copy-on-write snapshot of elevation arrays consumed by
    /// the engine SegmentDetector window-search kernel.
    struct ElevationSegmentDetectionSnapshot: Sendable {
        let cumulativeAscentMeters: [Double]
        let cumulativeDescentMeters: [Double]
        let reliableIntervalCounts: [Double]
        let reliableRunIdentifiers: [Int?]
    }

    /// Returns the exact internal elevation arrays through copy-on-write so
    /// segment detection can build its compact kernel input without
    /// recomputing any elevation values.
    func segmentDetectionSnapshot()
        -> ElevationSegmentDetectionSnapshot
    {
        ElevationSegmentDetectionSnapshot(
            cumulativeAscentMeters: cumulativeAscent,
            cumulativeDescentMeters: cumulativeDescent,
            reliableIntervalCounts: reliableIntervalCounts,
            reliableRunIdentifiers: reliableRunIdentifiers
        )
    }
}
