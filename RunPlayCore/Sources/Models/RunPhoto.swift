import Foundation

/// A photo the user added to a run in the library.
///
/// The library keeps a downscaled copy of the image without its metadata, and
/// this value: where on the route the photo belongs and when it was taken.
/// Nothing else of the original file is stored.
public struct RunPhoto: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let workoutID: UUID
    /// When the photo was taken, if its metadata said so.
    public var captureDate: Date?
    public var placement: RunPhotoPlacement

    public init(id: UUID = UUID(), workoutID: UUID, captureDate: Date?, placement: RunPhotoPlacement) {
        self.id = id
        self.workoutID = workoutID
        self.captureDate = captureDate
        self.placement = placement
    }
}

/// The place of a photo on a run's route.
public struct RunPhotoPlacement: Hashable, Sendable {
    /// What put the photo there.
    public enum Basis: String, Hashable, Sendable {
        /// The photo's GPS position is near the route.
        case location
        /// The photo was taken during the run.
        case time
    }

    /// The route position, as distance from the start.
    public var distanceFromStartMeters: Double
    /// The coordinate of that route position, not of the photo.
    public var latitude: Double
    public var longitude: Double
    public var basis: Basis

    public init(distanceFromStartMeters: Double, latitude: Double, longitude: Double, basis: Basis) {
        self.distanceFromStartMeters = distanceFromStartMeters
        self.latitude = latitude
        self.longitude = longitude
        self.basis = basis
    }
}

/// What a photo's metadata says about where and when it was taken.
public struct RunPhotoMetadata: Hashable, Sendable {
    public struct Coordinate: Hashable, Sendable {
        public var latitude: Double
        public var longitude: Double

        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    public var coordinate: Coordinate?
    public var captureTime: RunPhotoCaptureTime?

    public init(coordinate: Coordinate? = nil, captureTime: RunPhotoCaptureTime? = nil) {
        self.coordinate = coordinate
        self.captureTime = captureTime
    }
}

/// A capture time as photo metadata gives it.
public enum RunPhotoCaptureTime: Hashable, Sendable {
    /// A moment in time: the metadata gave the UTC offset.
    case absolute(Date)
    /// A clock reading without a time zone, kept as the date it would be at
    /// UTC+0. The moment is this date minus the UTC offset of the place.
    case wallClock(Date)

    /// The moment in time, given the UTC offset the run was recorded with.
    /// It is nil for a clock reading when that offset is not known.
    public func date(recordedUTCOffsetSeconds: Int?) -> Date? {
        switch self {
        case .absolute(let date):
            return date
        case .wallClock(let reading):
            guard let recordedUTCOffsetSeconds else { return nil }
            return reading.addingTimeInterval(-Double(recordedUTCOffsetSeconds))
        }
    }

    /// A capture time from a clock reading and, when the metadata has one, a
    /// UTC offset or the UTC time of the GPS fix.
    ///
    /// A GPS fix can be older than the photo, so its time is not the capture
    /// time. It does give the UTC offset of the clock: the difference between
    /// the two, to the nearest quarter of an hour.
    public static func from(
        wallClock reading: Date,
        utcOffsetSeconds: Int?,
        gpsDate: Date?
    ) -> RunPhotoCaptureTime {
        if let utcOffsetSeconds {
            return .absolute(reading.addingTimeInterval(-Double(utcOffsetSeconds)))
        }
        if let gpsDate {
            let quarterHour = 900.0
            let offset = (reading.timeIntervalSince(gpsDate) / quarterHour).rounded() * quarterHour
            // No place on Earth is further from UTC than this.
            if abs(offset) <= 14 * 3_600 {
                return .absolute(reading.addingTimeInterval(-offset))
            }
        }
        return .wallClock(reading)
    }
}
