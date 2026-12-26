/// Failures representable with a valid Span and owned output storage.
enum ElevationProfileError: Error, Equatable {
    case resourceLimit
    case invalidPolicy
    case invalidInputContract
}

/// A route point already compacted into the continuity groups used by elevation.
struct ElevationProfileInput: Sendable {
    let distanceMeters: Double
    /// `nil` when the point has no altitude.
    let altitudeMeters: Double?
    let continuityGroup: Int32

    init(distanceMeters: Double, altitudeMeters: Double?, continuityGroup: Int32) {
        self.distanceMeters = distanceMeters
        self.altitudeMeters = altitudeMeters
        self.continuityGroup = continuityGroup
    }
}

struct ElevationProfilePolicy: Sendable {
    let plausibleAltitudeMinimumMeters: Double
    let plausibleAltitudeMaximumMeters: Double
    let spikeMinimumDeviationMeters: Double
    let shortExcursionMinimumDeviationMeters: Double
    let shortExcursionMaximumSampleCount: UInt64
    let spikeMaximumNeighborDifferenceMeters: Double
    let spikeMaximumHorizontalSpanMeters: Double
    let smoothingRadiusMeters: Double
    let minimumReliableSampleCount: UInt64
    let gainLossDeadbandMeters: Double

    init(
        plausibleAltitudeMinimumMeters: Double,
        plausibleAltitudeMaximumMeters: Double,
        spikeMinimumDeviationMeters: Double,
        shortExcursionMinimumDeviationMeters: Double,
        shortExcursionMaximumSampleCount: UInt64,
        spikeMaximumNeighborDifferenceMeters: Double,
        spikeMaximumHorizontalSpanMeters: Double,
        smoothingRadiusMeters: Double,
        minimumReliableSampleCount: UInt64,
        gainLossDeadbandMeters: Double
    ) {
        self.plausibleAltitudeMinimumMeters = plausibleAltitudeMinimumMeters
        self.plausibleAltitudeMaximumMeters = plausibleAltitudeMaximumMeters
        self.spikeMinimumDeviationMeters = spikeMinimumDeviationMeters
        self.shortExcursionMinimumDeviationMeters = shortExcursionMinimumDeviationMeters
        self.shortExcursionMaximumSampleCount = shortExcursionMaximumSampleCount
        self.spikeMaximumNeighborDifferenceMeters = spikeMaximumNeighborDifferenceMeters
        self.spikeMaximumHorizontalSpanMeters = spikeMaximumHorizontalSpanMeters
        self.smoothingRadiusMeters = smoothingRadiusMeters
        self.minimumReliableSampleCount = minimumReliableSampleCount
        self.gainLossDeadbandMeters = gainLossDeadbandMeters
    }
}

struct ElevationProfileKernelSample: Sendable {
    var correctedAltitudeMeters = 0.0
    var cumulativeAscentMeters = 0.0
    var cumulativeDescentMeters = 0.0
    var cumulativeSignedChangeMeters = 0.0
    var reliableIntervalCount = 0.0
    var runIdentifier: Int32 = -1
    var reliableRunIdentifier: Int32 = -1
    var hasCorrectedAltitude = false
    var sourceAltitudeWasRejected = false
}

struct ElevationProfileResult: Sendable {
    let samples: [ElevationProfileKernelSample]
    let rejectedAltitudeCount: Int
    let runCount: Int
    let reliableRunCount: Int
    let hasMeaningfulElevation: Bool
    let totalAscentMeters: Double
    let totalDescentMeters: Double
}
