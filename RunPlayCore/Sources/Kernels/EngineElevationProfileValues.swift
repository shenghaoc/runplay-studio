/// Failures representable with a valid Span and owned output storage.
enum ElevationProfileError: Error, Equatable {
    case resourceLimit
    case invalidPolicy
    case invalidInputContract
}

/// A route point already compacted into the continuity groups used by elevation.
struct EngineElevationProfileInput: Sendable {
    let distanceMeters: Double
    let altitudeMeters: Double
    let continuityGroup: Int32
    // Keep the byte tag contract of the former C++ kernel for typed validation, including malformed inputs.
    let hasAltitude: UInt8

    init(distanceMeters: Double, altitudeMeters: Double, continuityGroup: Int32, hasAltitude: UInt8) {
        self.distanceMeters = distanceMeters
        self.altitudeMeters = altitudeMeters
        self.continuityGroup = continuityGroup
        self.hasAltitude = hasAltitude
    }
}

struct EngineElevationProfilePolicy: Sendable {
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

struct EngineElevationProfileSample: Sendable {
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

struct EngineElevationProfileResult: Sendable {
    let samples: [EngineElevationProfileSample]
    let rejectedAltitudeCount: Int
    let runCount: Int
    let reliableRunCount: Int
    let hasMeaningfulElevation: Bool
    let totalAscentMeters: Double
    let totalDescentMeters: Double
}
