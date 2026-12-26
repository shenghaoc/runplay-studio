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
    /// How long the camera takes to get here along the route.
    let animationSeconds: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Turns replay's ticks into camera targets for a map that follows the runner.
///
/// Replay moves the current point 30 times a second. The map camera gets a
/// target only every `updateInterval`, and a keyframe animation fills the
/// time between two targets. Along the route that interval is counted in the
/// run's own time at the replay speed, not on the clock: so the animation
/// knows which point gives the next target, and a late tick changes nothing.
/// The heading is the bearing along a stretch of the
/// route around the point, then smoothed, so GPS noise does not turn the map.
/// It stays as it is while the runner stands.
nonisolated struct RunnerFollowCamera: Sendable {
    /// The time between two camera targets: about four a second.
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
    /// The time, before and after the point, that tells if the runner moves.
    static let movementWindowSeconds = 2.0
    /// An animation lasts this much longer than the time to the next target,
    /// so one runs into the next and the camera does not stop between them.
    static let animationOverlap = 1.2
    /// The longest animation. Where points are further apart in time, a longer
    /// one would leave the camera far behind the runner's marker.
    static let maximumAnimationSeconds = 2.0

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

    /// The run's elapsed time at the last target.
    private var lastTargetSeconds: Double?
    private var lastIndex: Int?
    private var lastSeekCount: Int?
    private var lastJump: ContinuousClock.Instant?
    /// When the target that a drag still waits for is due; `nil` when none is
    /// held back. A paused replay sends no tick that would ask for it, so the
    /// owner calls `heldTarget` then.
    private(set) var heldUntil: ContinuousClock.Instant?
    private(set) var heading: Double?

    /// The camera target for the point at `index`, or `nil` when replay goes
    /// from the last target to it in less than `updateInterval`. A seek gives a target at once;
    /// `seekCount` tells a short one from playback. The seeks of a drag come
    /// close together, so they give one each `updateInterval`, and the last
    /// one is held until `heldUntil`.
    mutating func target(
        points: [RoutePoint],
        index: Int,
        now: ContinuousClock.Instant,
        seekCount: Int = 0,
        playbackSpeed: Double = 1
    ) -> RunnerFollowTarget? {
        guard points.indices.contains(index) else { return nil }
        let isJump = heldUntil != nil || seekCount != lastSeekCount || Self.isJump(points: points, from: lastIndex, to: index)
        lastSeekCount = seekCount
        if isJump, let lastJump, now - lastJump < Self.updateInterval {
            lastIndex = index
            heldUntil = lastJump + Self.updateInterval
            return nil
        }
        if !isJump, let lastTargetSeconds,
           !Self.isDue(points[index], after: lastTargetSeconds, playbackSpeed: playbackSpeed) {
            lastIndex = index
            return nil
        }
        let course = Self.course(points: points, index: index)
        if isJump {
            heading = course ?? heading
        } else if let course, Self.isMoving(points: points, index: index) {
            heading = Self.smoothed(from: heading, to: course, factor: Self.headingSmoothing)
        }
        // The first target is no seek, so it does not hold back the next one.
        if isJump, lastIndex != nil { lastJump = now }
        heldUntil = nil
        lastTargetSeconds = points[index].elapsedSeconds
        lastIndex = index
        return RunnerFollowTarget(
            latitude: points[index].latitude,
            longitude: points[index].longitude,
            heading: heading,
            isJump: isJump,
            animationSeconds: Self.animationSeconds(points: points, index: index, playbackSpeed: playbackSpeed)
        )
    }

    /// `heading` as the number closest to `current`, so the camera takes the
    /// short way around: 370 rather than 10 from 350. Without a heading the
    /// camera keeps its own.
    static func heading(_ heading: Double?, nearestTo current: Double) -> Double {
        guard let heading else { return current }
        return current + (heading - current).remainder(dividingBy: 360)
    }

    /// The target for the newest point of a drag, once `heldUntil` has come.
    mutating func heldTarget(points: [RoutePoint], now: ContinuousClock.Instant) -> RunnerFollowTarget? {
        guard heldUntil != nil, let lastIndex, let lastSeekCount else { return nil }
        return target(points: points, index: lastIndex, now: now, seekCount: lastSeekCount)
    }

    /// Forgets the last target, so the next point gives one at once.
    mutating func reset() {
        self = RunnerFollowCamera()
    }

    /// True when replay did not move from `previous` to `index` by itself:
    /// the first point, a step backward, a long step, or a new route segment.
    static func isJump(points: [RoutePoint], from previous: Int?, to index: Int) -> Bool {
        guard let previous, points.indices.contains(previous) else { return true }
        if index < previous { return true }
        if points[index].routeSegmentIndex != points[previous].routeSegmentIndex { return true }
        let moved = points[index].distanceFromStartMeters - points[previous].distanceFromStartMeters
        return abs(moved) > jumpMeters
    }

    /// The direction of travel at `index`: the bearing from the point one
    /// window behind to the point one window ahead, by route distance. Both
    /// are in the point's own route segment: no one ran across a gap.
    static func course(points: [RoutePoint], index: Int) -> Double? {
        guard points.indices.contains(index) else { return nil }
        let here = points[index].distanceFromStartMeters
        let segment = points[index].routeSegmentIndex
        var behind = index
        while behind > 0, points[behind - 1].routeSegmentIndex == segment,
              here - points[behind].distanceFromStartMeters < headingWindowMeters {
            behind -= 1
        }
        var ahead = index
        while ahead < points.count - 1, points[ahead + 1].routeSegmentIndex == segment,
              points[ahead].distanceFromStartMeters - here < headingWindowMeters {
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

    /// True when the runner moves at `index`, by the speed limit that moving
    /// time uses. The course alone does not tell: at a stop its two ends are
    /// before and after the stop.
    static func isMoving(points: [RoutePoint], index: Int) -> Bool {
        guard points.indices.contains(index) else { return false }
        let here = points[index]
        var first = index
        while first > 0, points[first - 1].routeSegmentIndex == here.routeSegmentIndex,
              here.elapsedSeconds - points[first].elapsedSeconds < movementWindowSeconds {
            first -= 1
        }
        var last = index
        while last < points.count - 1, points[last + 1].routeSegmentIndex == here.routeSegmentIndex,
              points[last].elapsedSeconds - here.elapsedSeconds < movementWindowSeconds {
            last += 1
        }
        let seconds = points[last].elapsedSeconds - points[first].elapsedSeconds
        guard seconds > 0 else { return false }
        let meters = points[last].distanceFromStartMeters - points[first].distanceFromStartMeters
        return meters / seconds > MovementDetectionPolicy().stopSpeedMetersPerSecond
    }

    /// True when replay needs `updateInterval` or more to come to `point` from
    /// the elapsed time `seconds`.
    private static func isDue(_ point: RoutePoint, after seconds: Double, playbackSpeed: Double) -> Bool {
        point.elapsedSeconds - seconds >= updateInterval / .seconds(1) * playbackSpeed
    }

    /// The time until replay gives the next target, plus the overlap. That
    /// target is the first point which is due, so the time is
    /// `updateInterval`, or longer where the points are further apart.
    static func animationSeconds(points: [RoutePoint], index: Int, playbackSpeed: Double) -> Double {
        var seconds = updateInterval / .seconds(1)
        if points.indices.contains(index), playbackSpeed > 0 {
            let here = points[index]
            let next = points[(index + 1)...]
                .lazy.prefix { $0.routeSegmentIndex == here.routeSegmentIndex }
                .first { isDue($0, after: here.elapsedSeconds, playbackSpeed: playbackSpeed) }
            if let next {
                seconds = (next.elapsedSeconds - here.elapsedSeconds) / playbackSpeed
            }
        }
        return min(seconds * animationOverlap, maximumAnimationSeconds)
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
