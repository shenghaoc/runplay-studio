import CoreLocation
import RunPlayCore

/// Where the map camera goes while it follows the runner.
nonisolated struct RunnerFollowTarget: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    /// The direction of travel in degrees from north, smoothed; `nil` where
    /// the route gives none yet.
    let heading: Double?
    /// True after a seek: the camera goes there at once, not along the route.
    let isJump: Bool

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Turns replay's ticks into camera targets for a map that follows the runner.
///
/// Replay moves the current point 30 times a second. The map camera gets a
/// target only every `updateInterval`, and MapKit's animation fills the time
/// between two targets. The heading is the bearing along a stretch of the
/// route around the point, then smoothed, so GPS noise does not turn the map.
nonisolated struct RunnerFollowCamera: Sendable {
    /// The time between two camera targets: four a second.
    static let updateInterval: Duration = .milliseconds(250)
    /// The length of route, behind and ahead of the point, that gives the
    /// direction of travel.
    static let headingWindowMeters = 40.0
    /// The share of a new direction that one target takes over.
    static let headingSmoothing = 0.35
    /// A move of more than this between two ticks is a seek, not replay.
    static let jumpMeters = 150.0
    /// A stretch shorter than this gives no direction (the runner stands).
    static let minimumCourseMeters = 5.0

    /// The camera's distance from the runner when the map shows more than
    /// `maximumKeptDistanceMeters` as following starts.
    static let defaultDistanceMeters = 1_200.0
    /// Up to this distance, following keeps the zoom the user has chosen.
    static let maximumKeptDistanceMeters = 6_000.0

    /// The camera's distance from the runner for the time that it follows.
    /// `current` is the camera's distance as following starts.
    static func cameraDistance(current: Double?) -> Double {
        guard let current, current.isFinite, current > 0, current <= maximumKeptDistanceMeters else {
            return defaultDistanceMeters
        }
        return current
    }

    private var lastUpdate: ContinuousClock.Instant?
    private var lastIndex: Int?
    private(set) var heading: Double?

    /// The camera target for the point at `index`, or `nil` when the last
    /// target is newer than `updateInterval`. A seek always gives a target.
    mutating func target(
        points: [RoutePoint],
        index: Int,
        now: ContinuousClock.Instant
    ) -> RunnerFollowTarget? {
        guard points.indices.contains(index) else { return nil }
        let isJump = Self.isJump(points: points, from: lastIndex, to: index)
        if !isJump, let lastUpdate, now - lastUpdate < Self.updateInterval {
            lastIndex = index
            return nil
        }
        let course = Self.course(points: points, index: index)
        if isJump {
            heading = course ?? heading
        } else if let course {
            heading = Self.smoothed(from: heading, to: course, factor: Self.headingSmoothing)
        }
        lastUpdate = now
        lastIndex = index
        return RunnerFollowTarget(
            latitude: points[index].latitude,
            longitude: points[index].longitude,
            heading: heading,
            isJump: isJump
        )
    }

    /// Forgets the last target, so the next point gives one at once.
    mutating func reset() {
        self = RunnerFollowCamera()
    }

    /// True when replay did not move from `previous` to `index` by itself:
    /// the first point, a step backward, or a long step.
    static func isJump(points: [RoutePoint], from previous: Int?, to index: Int) -> Bool {
        guard let previous, points.indices.contains(previous) else { return true }
        if index < previous { return true }
        let moved = points[index].distanceFromStartMeters - points[previous].distanceFromStartMeters
        return abs(moved) > jumpMeters
    }

    /// The direction of travel at `index`: the bearing from the point one
    /// window behind to the point one window ahead, by route distance.
    static func course(points: [RoutePoint], index: Int) -> Double? {
        guard points.indices.contains(index) else { return nil }
        let here = points[index].distanceFromStartMeters
        var behind = index
        while behind > 0, here - points[behind].distanceFromStartMeters < headingWindowMeters {
            behind -= 1
        }
        var ahead = index
        while ahead < points.count - 1, points[ahead].distanceFromStartMeters - here < headingWindowMeters {
            ahead += 1
        }
        let from = points[behind]
        let to = points[ahead]
        guard to.distanceFromStartMeters - from.distanceFromStartMeters >= minimumCourseMeters else { return nil }
        return bearing(
            fromLatitude: from.latitude, longitude: from.longitude,
            toLatitude: to.latitude, longitude: to.longitude
        )
    }

    /// The initial great-circle bearing in degrees, 0 to 360, north = 0.
    static func bearing(
        fromLatitude latitude1: Double, longitude longitude1: Double,
        toLatitude latitude2: Double, longitude longitude2: Double
    ) -> Double {
        let phi1 = latitude1 * .pi / 180
        let phi2 = latitude2 * .pi / 180
        let deltaLambda = (longitude2 - longitude1) * .pi / 180
        let y = sin(deltaLambda) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(deltaLambda)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    /// `previous` turned toward `target` by `factor` of the shorter way round.
    static func smoothed(from previous: Double?, to target: Double, factor: Double) -> Double {
        guard let previous else { return target }
        let difference = (target - previous + 540).truncatingRemainder(dividingBy: 360) - 180
        return (previous + difference * factor + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// The map imagery of the route map; the user's choice is a saved preference.
nonisolated enum RouteMapStyleChoice: String, CaseIterable, Sendable {
    case standard
    case satellite
    case hybrid

    /// The `@AppStorage` key of the choice.
    static let storageKey = "routeMapStyle"

    var displayName: String {
        switch self {
        case .standard: studioLocalized("Standard")
        case .satellite: studioLocalized("Satellite")
        case .hybrid: studioLocalized("Hybrid")
        }
    }

    /// True where the map shows photographs.
    var showsImagery: Bool { self != .standard }

    /// Added to the width of a route line, so that it stays readable on
    /// photographs.
    var extraLineWidth: CGFloat { showsImagery ? 1.5 : 0 }
}
