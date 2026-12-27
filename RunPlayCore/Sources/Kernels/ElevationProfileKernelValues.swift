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
