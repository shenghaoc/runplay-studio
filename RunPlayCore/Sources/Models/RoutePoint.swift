import Foundation

/// A single GPS point along a running route with optional biometric data.
public struct RoutePoint: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var timestamp: Date
    public var latitude: Double
    public var longitude: Double
    public var altitudeMeters: Double?
    /// Terrain elevation in metres sampled from user-supplied DEM tiles.
    ///
    /// Derived, not source data: it sits beside `altitudeMeters` and never
    /// overwrites it. When present, elevation analysis reads it in place of
    /// `altitudeMeters` (see `ElevationProfile`). `nil` when the point has not
    /// been DEM-corrected, when no tile covered it, or when recorded barometric
    /// altitude outranks DEM. Uncorrected points omit the key when encoded.
    public var demAltitudeMeters: Double?
    public var distanceFromStartMeters: Double
    public var elapsedSeconds: Double
    public var speedMetersPerSecond: Double?
    public var paceSecondsPerKilometer: Double?
    public var heartRateBPM: Double?
    public var cadence: Double?
    /// Running power in watts, when the source recorded it (native FIT record
    /// power or a recognized developer field such as Stryd or Garmin running
    /// power). `nil` when the source carried no power data.
    public var powerWatts: Double?
    /// Running dynamics: ground contact time in milliseconds.
    public var groundContactTimeMilliseconds: Double?
    /// Running dynamics: vertical oscillation in millimeters.
    public var verticalOscillationMillimeters: Double?
    /// Running dynamics: vertical ratio in percent.
    public var verticalRatioPercent: Double?
    /// Running dynamics: stance time balance in percent.
    public var stanceTimeBalancePercent: Double?
    /// Running dynamics: step length in meters.
    public var stepLengthMeters: Double?
    public var horizontalAccuracy: Double?
    /// Index of the continuous route segment this point belongs to.
    /// The first segment uses index 0. Each GPX `<trkseg>` boundary, each TCX
    /// `<Track>` boundary that `TCXRouteContinuityResolver` finds
    /// discontinuous, each FIT timer pause, and each inferred recording gap
    /// increments the index. Points in distinct segments are not connected by
    /// geometry, distance, speed, or elevation calculations.
    public var routeSegmentIndex: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double? = nil,
        demAltitudeMeters: Double? = nil,
        distanceFromStartMeters: Double = 0,
        elapsedSeconds: Double = 0,
        speedMetersPerSecond: Double? = nil,
        paceSecondsPerKilometer: Double? = nil,
        heartRateBPM: Double? = nil,
        cadence: Double? = nil,
        powerWatts: Double? = nil,
        groundContactTimeMilliseconds: Double? = nil,
        verticalOscillationMillimeters: Double? = nil,
        verticalRatioPercent: Double? = nil,
        stanceTimeBalancePercent: Double? = nil,
        stepLengthMeters: Double? = nil,
        horizontalAccuracy: Double? = nil,
        routeSegmentIndex: Int = 0
    ) {
        self.id = id
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.demAltitudeMeters = demAltitudeMeters
        self.distanceFromStartMeters = distanceFromStartMeters
        self.elapsedSeconds = elapsedSeconds
        self.speedMetersPerSecond = speedMetersPerSecond
        self.paceSecondsPerKilometer = paceSecondsPerKilometer
        self.heartRateBPM = heartRateBPM
        self.cadence = cadence
        self.powerWatts = powerWatts
        self.groundContactTimeMilliseconds = groundContactTimeMilliseconds
        self.verticalOscillationMillimeters = verticalOscillationMillimeters
        self.verticalRatioPercent = verticalRatioPercent
        self.stanceTimeBalancePercent = stanceTimeBalancePercent
        self.stepLengthMeters = stepLengthMeters
        self.horizontalAccuracy = horizontalAccuracy
        self.routeSegmentIndex = routeSegmentIndex
    }
}
