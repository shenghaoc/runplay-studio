import Foundation

/// Centralised thresholds for movement/stop detection.
///
/// Defaults are conservative running-oriented values using hysteresis.
public struct MovementDetectionPolicy: Hashable, Sendable {
    /// Speed (m/s) at or below which a sustained interval may be stopped.
    /// The default is about 2.2 km/h.
    public var stopSpeedMetersPerSecond: Double

    /// Speed (m/s) at or above which an interval with reliable timing is moving,
    /// if it also covers more than `maximumStationaryRadiusMeters`. One that is
    /// fast enough but covers less is uncertain, which still counts as moving
    /// time.
    /// Must be greater than `stopSpeedMetersPerSecond` for hysteresis.
    public var resumeSpeedMetersPerSecond: Double

    /// Minimum duration (seconds) of sustained low-speed evidence before
    /// classifying as stopped.
    public var minimumStopDurationSeconds: Double

    /// Minimum duration (seconds) of resumed movement. A moving run shorter
    /// than this and than `minimumResumeDistanceMeters` is uncertain.
    public var minimumResumeDurationSeconds: Double

    /// Minimum cumulative distance (meters) of resumed movement; see
    /// `minimumResumeDurationSeconds`.
    public var minimumResumeDistanceMeters: Double

    /// Maximum straight-line displacement (meters) between two consecutive
    /// points to be considered stationary.
    public var maximumStationaryRadiusMeters: Double

    /// Maximum recorded distance (meters) between two consecutive points to be
    /// considered stationary.
    public var maximumStationaryDriftMeters: Double

    /// Minimum duration (seconds) of an interval for direct speed evidence
    /// to be considered reliable.
    public var minimumReliableIntervalDurationSeconds: Double

    /// Maximum interval duration (seconds) used for direct speed evidence.
    /// Longer intervals, and ones shorter than
    /// `minimumReliableIntervalDurationSeconds`, are judged by distance.
    public var maximumDirectSpeedIntervalDurationSeconds: Double

    /// Minimum number of reliable intervals needed for a confident estimate.
    public var minimumReliableSampleCount: Int

    /// Cancellation is checked every this many route points.
    public var cancellationCheckStride: Int

    public init(
        stopSpeedMetersPerSecond: Double = 0.6,
        resumeSpeedMetersPerSecond: Double = 1.0,
        minimumStopDurationSeconds: Double = 4.0,
        minimumResumeDurationSeconds: Double = 3.0,
        minimumResumeDistanceMeters: Double = 5.0,
        maximumStationaryRadiusMeters: Double = 10.0,
        maximumStationaryDriftMeters: Double = 20.0,
        minimumReliableIntervalDurationSeconds: Double = 0.5,
        maximumDirectSpeedIntervalDurationSeconds: Double = 30.0,
        minimumReliableSampleCount: Int = 10,
        cancellationCheckStride: Int = 2048
    ) {
        self.stopSpeedMetersPerSecond = max(0.01, stopSpeedMetersPerSecond)
        self.resumeSpeedMetersPerSecond = max(self.stopSpeedMetersPerSecond + 0.01, resumeSpeedMetersPerSecond)
        self.minimumStopDurationSeconds = max(0.5, minimumStopDurationSeconds)
        self.minimumResumeDurationSeconds = max(0.5, minimumResumeDurationSeconds)
        self.minimumResumeDistanceMeters = max(0, minimumResumeDistanceMeters)
        self.maximumStationaryRadiusMeters = max(0.5, maximumStationaryRadiusMeters)
        self.maximumStationaryDriftMeters = max(1.0, maximumStationaryDriftMeters)
        self.minimumReliableIntervalDurationSeconds = max(0.5, minimumReliableIntervalDurationSeconds)
        self.maximumDirectSpeedIntervalDurationSeconds = max(self.minimumReliableIntervalDurationSeconds * 2,
                                                             maximumDirectSpeedIntervalDurationSeconds)
        self.minimumReliableSampleCount = max(1, minimumReliableSampleCount)
        self.cancellationCheckStride = max(1, cancellationCheckStride)
    }

    public static let runningDefault = MovementDetectionPolicy()
}
