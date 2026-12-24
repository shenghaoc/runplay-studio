import Foundation

/// A notable segment of a running route.
public struct SegmentHighlight: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var type: SegmentType
    public var title: String
    public var subtitle: String
    public var startDistanceMeters: Double
    public var endDistanceMeters: Double
    public var startElapsedSeconds: Double
    public var endElapsedSeconds: Double
    /// The segment's time on its type's clock (`SegmentType.clock`), which its
    /// pace uses too.
    public var durationSeconds: Double
    public var distanceMeters: Double
    public var paceSecondsPerKilometer: Double?
    public var elevationDeltaMeters: Double?
    public var averageHeartRate: Double?
    /// Time-weighted mean of the valid power in the segment in watts, when
    /// carried. It is the plain mean when no interval between two readings
    /// counts (`TimeWeightedMean`).
    public var averagePowerWatts: Double?
    public var sourcePointRange: Range<Int>
    public var displayPriority: Int

    public init(
        id: UUID = UUID(),
        type: SegmentType,
        title: String,
        subtitle: String,
        startDistanceMeters: Double,
        endDistanceMeters: Double,
        startElapsedSeconds: Double,
        endElapsedSeconds: Double,
        durationSeconds: Double,
        distanceMeters: Double,
        paceSecondsPerKilometer: Double? = nil,
        elevationDeltaMeters: Double? = nil,
        averageHeartRate: Double? = nil,
        averagePowerWatts: Double? = nil,
        sourcePointRange: Range<Int>,
        displayPriority: Int = 0
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.startDistanceMeters = startDistanceMeters
        self.endDistanceMeters = endDistanceMeters
        self.startElapsedSeconds = startElapsedSeconds
        self.endElapsedSeconds = endElapsedSeconds
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.paceSecondsPerKilometer = paceSecondsPerKilometer
        self.elevationDeltaMeters = elevationDeltaMeters
        self.averageHeartRate = averageHeartRate
        self.averagePowerWatts = averagePowerWatts
        self.sourcePointRange = sourcePointRange
        self.displayPriority = displayPriority
    }

    public var formattedPace: String {
        DisplayFormatter.formatPace(paceSecondsPerKilometer)
    }

    public var formattedDuration: String {
        DisplayFormatter.formatElapsed(durationSeconds)
    }

    public var elapsedDurationSeconds: Double {
        guard startElapsedSeconds.isFinite, endElapsedSeconds.isFinite else { return 0 }
        return max(0, endElapsedSeconds - startElapsedSeconds)
    }

    public var formattedDistance: String {
        DisplayFormatter.formatDistance(distanceMeters)
    }

    public var formattedElevation: String {
        DisplayFormatter.formatElevationDelta(elevationDeltaMeters)
    }

    /// Title in the app's language, or in `locale`'s when given.
    ///
    /// `title` is stored English (library files and the segments CSV keep it
    /// invariant); a detected highlight is named by its type here instead.
    public func displayTitle(locale: Locale? = nil) -> String {
        switch type {
        case .fastest400m, .fastest1km, .slowest1km, .biggestClimb, .biggestDescent:
            return type.localizedName(locale: locale)
        case .slowdown, .custom:
            return title
        }
    }

    /// Subtitle in the app's language and number format, rebuilt from the
    /// stored pace or elevation change; falls back to the stored English text.
    public func displaySubtitle(locale: Locale? = nil) -> String {
        switch type {
        case .fastest400m, .fastest1km, .slowest1km:
            guard let pace = paceSecondsPerKilometer else { return subtitle }
            return DisplayFormatter.formatPace(pace, locale: locale)
        case .biggestClimb, .biggestDescent:
            guard let delta = elevationDeltaMeters, delta.isFinite else { return subtitle }
            let climb = DisplayFormatter.formatElevation(abs(delta), locale: locale)
            return "\(climb) \(delta >= 0 ? "↑" : "↓")"
        case .slowdown, .custom:
            return subtitle
        }
    }
}

/// The clock a segment's duration and pace are measured on.
public enum SegmentClock: String, Codable, Sendable {
    /// Pauses inside the segment count, as on a race clock.
    case elapsed
    /// Pauses are left out.
    case active
}

/// Types of notable route segments.
public enum SegmentType: String, Codable, Hashable, CaseIterable, Sendable {
    case fastest400m
    case fastest1km
    case slowest1km
    case biggestClimb
    case biggestDescent
    case slowdown
    case custom

    /// Best efforts count pauses. The slowest kilometre does not, or it would
    /// always be the one with the longest rest. `custom` is a personal-record
    /// window.
    public var clock: SegmentClock {
        switch self {
        case .fastest400m, .fastest1km, .custom: return .elapsed
        case .slowest1km, .biggestClimb, .biggestDescent, .slowdown: return .active
        }
    }

    /// Name in the app's language.
    public var displayName: String {
        localizedName(locale: nil)
    }

    /// Name in the app's language, or in `locale`'s when given.
    public func localizedName(locale: Locale?) -> String {
        switch self {
        case .fastest400m: return coreLocalized("Fastest 400m", locale: locale)
        case .fastest1km: return coreLocalized("Fastest Kilometer", locale: locale)
        case .slowest1km: return coreLocalized("Slowest Kilometer", locale: locale)
        case .biggestClimb: return coreLocalized("Biggest Climb", locale: locale)
        case .biggestDescent: return coreLocalized("Biggest Descent", locale: locale)
        case .slowdown: return coreLocalized("Slowdown", locale: locale)
        case .custom: return coreLocalized("Custom", locale: locale)
        }
    }

    /// The English name stored in a highlight's `title`, independent of the
    /// app's language, so library files and CSV exports stay invariant.
    public var canonicalTitle: String {
        switch self {
        case .fastest400m: return "Fastest 400m"
        case .fastest1km: return "Fastest Kilometer"
        case .slowest1km: return "Slowest Kilometer"
        case .biggestClimb: return "Biggest Climb"
        case .biggestDescent: return "Biggest Descent"
        case .slowdown: return "Slowdown"
        case .custom: return "Custom"
        }
    }

    public var icon: String {
        switch self {
        case .fastest400m: return "bolt.fill"
        case .fastest1km: return "hare.fill"
        case .slowest1km: return "tortoise.fill"
        case .biggestClimb: return "mountain.2.fill"
        case .biggestDescent: return "arrow.down.right.circle.fill"
        case .slowdown: return "chart.line.downtrend.xyaxis"
        case .custom: return "mappin.and.ellipse"
        }
    }

    public var color: String {
        switch self {
        case .fastest400m, .fastest1km: return "blue"
        case .slowest1km: return "red"
        case .biggestClimb: return "orange"
        case .biggestDescent: return "purple"
        case .slowdown: return "yellow"
        case .custom: return "gray"
        }
    }
}
