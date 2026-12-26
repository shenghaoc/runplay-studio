import Foundation

/// Metrics at the currently selected replay position.
///
/// This is a snapshot used to drive the current metrics panel and synchronized
/// views. Pace and speed are the smoothed speed (`SmoothedSpeedSeries`) and
/// altitude is the corrected one, not the route point's raw values.
public struct SelectedMetrics: Sendable {
    public var elapsedSeconds: Double?
    public var activeSeconds: Double?
    public var movingSeconds: Double?
    public var stoppedSeconds: Double?
    public var movementState: MovementState?
    public var isInRecordingGap: Bool
    public var distanceMeters: Double?
    public var paceSecondsPerKilometer: Double?
    public var altitudeMeters: Double?
    public var heartRateBPM: Double?
    public var speedMetersPerSecond: Double?
    public var cadence: Double?
    public var powerWatts: Double?
    public var splitIndex: Int?
    /// Zero-based index into `workout.recordedLaps`, if any.
    public var recordedLapIndex: Int?

    public init(
        elapsedSeconds: Double? = nil,
        distanceMeters: Double? = nil,
        paceSecondsPerKilometer: Double? = nil,
        altitudeMeters: Double? = nil,
        heartRateBPM: Double? = nil,
        speedMetersPerSecond: Double? = nil,
        cadence: Double? = nil,
        powerWatts: Double? = nil,
        splitIndex: Int? = nil,
        recordedLapIndex: Int? = nil
    ) {
        self.init(
            elapsedSeconds: elapsedSeconds,
            activeSeconds: nil,
            movingSeconds: nil,
            stoppedSeconds: nil,
            movementState: nil,
            isInRecordingGap: false,
            distanceMeters: distanceMeters,
            paceSecondsPerKilometer: paceSecondsPerKilometer,
            altitudeMeters: altitudeMeters,
            heartRateBPM: heartRateBPM,
            speedMetersPerSecond: speedMetersPerSecond,
            cadence: cadence,
            powerWatts: powerWatts,
            splitIndex: splitIndex,
            recordedLapIndex: recordedLapIndex
        )
    }

    public init(
        elapsedSeconds: Double? = nil,
        activeSeconds: Double?,
        movingSeconds: Double? = nil,
        stoppedSeconds: Double? = nil,
        movementState: MovementState? = nil,
        isInRecordingGap: Bool = false,
        distanceMeters: Double? = nil,
        paceSecondsPerKilometer: Double? = nil,
        altitudeMeters: Double? = nil,
        heartRateBPM: Double? = nil,
        speedMetersPerSecond: Double? = nil,
        cadence: Double? = nil,
        powerWatts: Double? = nil,
        splitIndex: Int? = nil,
        recordedLapIndex: Int? = nil
    ) {
        self.elapsedSeconds = elapsedSeconds
        self.activeSeconds = activeSeconds
        self.movingSeconds = movingSeconds
        self.stoppedSeconds = stoppedSeconds
        self.movementState = movementState
        self.isInRecordingGap = isInRecordingGap
        self.distanceMeters = distanceMeters
        self.paceSecondsPerKilometer = paceSecondsPerKilometer
        self.altitudeMeters = altitudeMeters
        self.heartRateBPM = heartRateBPM
        self.speedMetersPerSecond = speedMetersPerSecond
        self.cadence = cadence
        self.powerWatts = powerWatts
        self.splitIndex = splitIndex
        self.recordedLapIndex = recordedLapIndex
    }

    public var formattedElapsed: String {
        DisplayFormatter.formatElapsed(elapsedSeconds)
    }

    public var formattedActive: String {
        DisplayFormatter.formatElapsed(activeSeconds)
    }

    public var formattedMoving: String {
        DisplayFormatter.formatElapsed(movingSeconds)
    }

    public var formattedStopped: String {
        DisplayFormatter.formatElapsed(stoppedSeconds)
    }

    /// Uncertain counts as moving, as it does in the moving time.
    public var movementStateLabel: String {
        switch movementState {
        case .moving, .uncertain: return coreLocalized("Moving")
        case .stopped: return coreLocalized("Stopped")
        case .paused: return coreLocalized("Paused")
        case .none: return "---"
        }
    }

    public var formattedDistance: String {
        DisplayFormatter.formatDistanceKm(distanceMeters)
    }

    public var formattedPace: String {
        DisplayFormatter.formatPace(paceSecondsPerKilometer)
    }

    public var formattedElevation: String {
        DisplayFormatter.formatElevation(altitudeMeters)
    }

    public var formattedHeartRate: String {
        DisplayFormatter.formatHeartRate(heartRateBPM)
    }

    public var formattedSpeed: String {
        DisplayFormatter.formatSpeed(speedMetersPerSecond)
    }

    public var formattedCadence: String {
        DisplayFormatter.formatCadence(cadence)
    }

    public var formattedPower: String {
        DisplayFormatter.formatPower(powerWatts)
    }

    public var formattedSplit: String {
        guard let idx = splitIndex else { return "---" }
        return coreLocalized("Split \(idx + 1)")
    }

}
