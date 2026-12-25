import Foundation
import MapKit
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct RunnerFollowCameraTests {
    /// A route that goes `metersPerPoint` a second along `bearing`, from the
    /// equator, with a sideways error of `noiseMeters` on every second point.
    private static func route(
        count: Int,
        bearing: Double,
        metersPerPoint: Double = 3,
        noiseMeters: Double = 0
    ) -> [RoutePoint] {
        let metersPerDegree = 111_320.0
        let radians = bearing * .pi / 180
        return (0..<count).map { index in
            let along = Double(index) * metersPerPoint
            let side = index.isMultiple(of: 2) ? noiseMeters : -noiseMeters
            let north = along * cos(radians) - side * sin(radians)
            let east = along * sin(radians) + side * cos(radians)
            return RoutePoint(
                timestamp: Date(timeIntervalSince1970: Double(index)),
                latitude: north / metersPerDegree,
                longitude: east / metersPerDegree,
                distanceFromStartMeters: along,
                elapsedSeconds: Double(index)
            )
        }
    }

    private static func turn(from first: Double, to second: Double) -> Double {
        abs((second - first + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    // MARK: - Throttle

    /// Replay ticks 30 times a second; the camera gets about four targets a
    /// second.
    @Test func testThirtyTicksASecondGiveFourTargetsASecond() {
        let points = Self.route(count: 400, bearing: 90)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        var targets = 0

        for tick in 0..<300 {
            let now = start + .milliseconds(tick * 1_000 / 30)
            if camera.target(points: points, index: tick, now: now, playbackSpeed: 30) != nil {
                targets += 1
            }
        }

        // Ten seconds of replay.
        #expect((38...41).contains(targets))
    }

    @Test func testFirstPointGivesATargetAtOnce() throws {
        let points = Self.route(count: 100, bearing: 0)
        var camera = RunnerFollowCamera()

        let targetAnswer = camera.target(points: points, index: 50, now: .now)
        let target = try #require(targetAnswer)

        #expect(target.isJump)
        #expect(target.latitude == points[50].latitude)
        #expect(target.longitude == points[50].longitude)
    }

    @Test func testIndexOutsideTheRouteGivesNoTarget() {
        var camera = RunnerFollowCamera()

        #expect(camera.target(points: [], index: 0, now: .now) == nil)
        #expect(camera.target(points: Self.route(count: 3, bearing: 0), index: 3, now: .now) == nil)
    }

    // MARK: - Seeking, pausing, speed

    /// A seek moves the camera at once, also inside the throttle interval.
    @Test func testSeekGivesAJumpTargetInsideTheInterval() throws {
        let points = Self.route(count: 2_000, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start)

        let forwardAnswer = camera.target(points: points, index: 1_500, now: start + .milliseconds(10))
        let forward = try #require(forwardAnswer)
        let backwardAnswer = camera.target(points: points, index: 1_499, now: start + .milliseconds(300))
        let backward = try #require(backwardAnswer)

        #expect(forward.isJump)
        #expect(backward.isJump)
    }

    /// Dragging the replay slider a little moves the paused replay a few
    /// metres, with no tick after it that could correct the camera.
    @Test func testShortForwardSeekGivesATargetInsideTheInterval() throws {
        let points = Self.route(count: 100, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start, seekCount: 4)

        let tick = camera.target(points: points, index: 11, now: start + .milliseconds(10), seekCount: 4, playbackSpeed: 8)
        let seekAnswer = camera.target(points: points, index: 13, now: start + .milliseconds(20), seekCount: 5)
        let seek = try #require(seekAnswer)

        #expect(tick == nil)
        #expect(seek.isJump)
        #expect(seek.latitude == points[13].latitude)
    }

    /// Playback can stop on a point that got no target. A seek that stays on
    /// that point gives it; asking twice for one seek gives it once.
    @Test func testSeekOnTheSamePointGivesTheTargetThatPlaybackHeldBack() throws {
        let points = Self.route(count: 100, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start, seekCount: 4)

        let tick = camera.target(points: points, index: 12, now: start + .milliseconds(100), seekCount: 4, playbackSpeed: 16)
        let seekAnswer = camera.target(points: points, index: 12, now: start + .milliseconds(120), seekCount: 5)
        let again = camera.target(points: points, index: 12, now: start + .milliseconds(120), seekCount: 5)
        let seek = try #require(seekAnswer)

        #expect(tick == nil)
        #expect(seek.latitude == points[12].latitude)
        #expect(again == nil)
    }

    @Test func testTheCameraTurnsTheShortWayAround() {
        #expect(RunnerFollowCamera.heading(10, nearestTo: 350) == 370)
        #expect(RunnerFollowCamera.heading(350, nearestTo: 10) == -10)
        #expect(RunnerFollowCamera.heading(200, nearestTo: 180) == 200)
        #expect(RunnerFollowCamera.heading(nil, nearestTo: 42) == 42)
    }

    /// A drag sends a seek for each mouse event. The camera gets the first at
    /// once, then four a second, and it ends on the last point, although a
    /// paused replay sends nothing after the drag.
    @Test func testADragIsThrottledAndEndsOnItsLastPoint() throws {
        let points = Self.route(count: 1_000, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start, seekCount: 0)

        // One second at 100 events a second, forward and then back.
        var targets: [RunnerFollowTarget] = []
        var last = 0
        for event in 1...100 {
            last = event <= 50 ? 10 + event * 8 : 410 - (event - 50) * 3
            let now = start + .milliseconds(event * 10)
            if let target = camera.target(points: points, index: last, now: now, seekCount: event) {
                targets.append(target)
            }
        }

        #expect(targets.first?.latitude == points[18].latitude, "the first seek moves the camera at once")
        #expect((4...5).contains(targets.count))
        #expect(targets.last?.latitude != points[last].latitude)
        let due = try #require(camera.heldUntil)
        #expect(due <= start + .seconds(1) + RunnerFollowCamera.updateInterval)
        let endAnswer = camera.heldTarget(points: points, now: due)
        let end = try #require(endAnswer)
        #expect(end.isJump)
        #expect(end.latitude == points[last].latitude)
        #expect(camera.heldUntil == nil)
    }

    /// At the highest replay speed the point moves several points a tick.
    /// That is still replay, so the throttle holds.
    @Test func testFastReplayIsNotASeek() {
        let points = Self.route(count: 4_000, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        var jumps = 0
        var targets = 0

        // 8× speed at 3 m/s: 0.8 m a tick.
        for tick in 1...300 {
            let now = start + .milliseconds(tick * 1_000 / 30)
            if let target = camera.target(points: points, index: tick * 8 / 30, now: now, playbackSpeed: 8) {
                targets += 1
                if target.isJump, tick > 1 { jumps += 1 }
            }
        }

        #expect(jumps == 0)
        #expect((38...41).contains(targets))
    }

    /// A paused replay sends no ticks. The next tick after a long pause is a
    /// normal target, not a jump.
    @Test func testPlayAfterAPauseGoesOnWithoutAJump() throws {
        let points = Self.route(count: 100, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start)

        let targetAnswer = camera.target(points: points, index: 11, now: start + .seconds(60))
        let target = try #require(targetAnswer)

        #expect(!target.isJump)
    }

    @Test func testResetMakesTheNextPointAFirstPoint() throws {
        let points = Self.route(count: 100, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        _ = camera.target(points: points, index: 10, now: start)

        camera.reset()
        let targetAnswer = camera.target(points: points, index: 11, now: start + .milliseconds(1))
        let target = try #require(targetAnswer)

        #expect(target.isJump)
        #expect(camera.heading == target.heading)
    }

    // MARK: - Animation length

    /// With a point a second the index changes once a second, so the camera
    /// needs that long for its way, not the throttle's 250 ms.
    @Test func testAnimationLastsUntilTheNextPoint() {
        func seconds(_ points: [RoutePoint], speed: Double) -> Double {
            RunnerFollowCamera.animationSeconds(points: points, index: 5, playbackSpeed: speed)
        }
        let everySecond = Self.route(count: 20, bearing: 0)
        let everyMinute = everySecond.map { point in
            RoutePoint(
                timestamp: point.timestamp, latitude: point.latitude, longitude: point.longitude,
                distanceFromStartMeters: point.distanceFromStartMeters, elapsedSeconds: point.elapsedSeconds * 60
            )
        }

        #expect(abs(seconds(everySecond, speed: 1) - 1.2) < 0.001)
        #expect(abs(seconds(everySecond, speed: 2) - 0.6) < 0.001)
        #expect(abs(seconds(everySecond, speed: 8) - 0.3) < 0.001)
        #expect(seconds(everyMinute, speed: 1) == RunnerFollowCamera.maximumAnimationSeconds)
    }

    /// Each animation lasts until the next target, at every speed that brings
    /// a point within the longest animation. Ticks are a little irregular, as
    /// a timer's are, and the points come at, below and above the throttle's
    /// interval. As in the map, only a new point asks for a target.
    @Test func testTheCameraNeverWaitsBetweenTwoTargets() throws {
        for secondsPerPoint in [1.0, 1.5, 3] {
            let points = Self.route(count: 900, bearing: 0).map { point in
                RoutePoint(
                    timestamp: point.timestamp, latitude: point.latitude, longitude: point.longitude,
                    distanceFromStartMeters: point.distanceFromStartMeters,
                    elapsedSeconds: point.elapsedSeconds * secondsPerPoint
                )
            }
            for speed in PlaybackEngine.speedOptions where secondsPerPoint / speed <= 1.5 {
                var camera = RunnerFollowCamera()
                let start = ContinuousClock.now
                var arrival: Double?
                var lastIndex: Int?
                for tick in 0..<900 {
                    let now = Double(tick) / 30 + [0, 0.003, -0.002, 0.004][tick % 4]
                    let index = Int(Double(tick) / 30 * speed / secondsPerPoint + 0.000_001)
                    guard index != lastIndex else { continue }
                    lastIndex = index
                    guard let target = camera.target(
                        points: points, index: index, now: start + .seconds(now), playbackSpeed: speed
                    ) else { continue }
                    if let arrival { #expect(now <= arrival, "\(secondsPerPoint) s a point at \(speed)×") }
                    // The first target is a jump, with a short move of its own.
                    arrival = target.isJump ? nil : now + target.animationSeconds
                }
            }
        }
    }

    /// At 4× a run with a point a second brings one every 250 ms. A late tick
    /// shows one point 32 ms late, so the next comes after only 200 ms. The
    /// camera must take that one too: its animation is over before another.
    @Test func testAPointAfterALateTickStillGivesATarget() {
        let points = Self.route(count: 20, bearing: 0)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now

        for (index, milliseconds) in [0, 250, 532, 732, 1_000].enumerated() {
            let target = camera.target(
                points: points, index: index, now: start + .milliseconds(milliseconds), playbackSpeed: 4
            )
            #expect(target != nil, "point \(index)")
        }
    }

    // MARK: - Route segments

    /// A new route segment starts where recording went on, maybe near the end
    /// of the last one. The camera does not travel along the gap, and the
    /// heading does not come from it.
    @Test func testANewRouteSegmentIsAJumpWithItsOwnCourse() throws {
        let north = Self.route(count: 50, bearing: 0)
        let end = try #require(north.last)
        let east = Self.route(count: 50, bearing: 90).map { point in
            RoutePoint(
                timestamp: end.timestamp.addingTimeInterval(60 + point.elapsedSeconds),
                latitude: end.latitude + 0.0005,
                longitude: end.longitude + point.longitude,
                distanceFromStartMeters: end.distanceFromStartMeters + point.distanceFromStartMeters,
                elapsedSeconds: end.elapsedSeconds + 60 + point.elapsedSeconds,
                routeSegmentIndex: 1
            )
        }
        let points = north + east
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        let lastAnswer = camera.target(points: points, index: 49, now: start)
        let last = try #require(lastAnswer)
        let nextAnswer = camera.target(points: points, index: 50, now: start + .milliseconds(10))
        let next = try #require(nextAnswer)

        #expect(Self.turn(from: 0, to: try #require(last.heading)) < 0.5)
        #expect(next.isJump)
        #expect(Self.turn(from: 90, to: try #require(next.heading)) < 0.5)
    }

    // MARK: - Heading

    @Test func testCourseFollowsTheRoute() throws {
        for bearing in [0.0, 45, 90, 180, 270, 315] {
            let points = Self.route(count: 100, bearing: bearing)
            let course = try #require(RunnerFollowCamera.course(points: points, index: 50))
            #expect(Self.turn(from: bearing, to: course) < 0.5, "bearing \(bearing)")
        }
    }

    /// GPS noise of 4 m to each side turns the point-to-point bearing by more
    /// than 100°. The course over 80 m of route stays within a few degrees.
    @Test func testCourseIgnoresGPSNoise() throws {
        let points = Self.route(count: 200, bearing: 90, noiseMeters: 4)
        let pointToPoint = RunnerFollowCamera.bearing(
            fromLatitude: points[100].latitude, longitude: points[100].longitude,
            toLatitude: points[101].latitude, longitude: points[101].longitude
        )
        #expect(Self.turn(from: 90, to: pointToPoint) > 60)

        for index in 60..<140 {
            let course = try #require(RunnerFollowCamera.course(points: points, index: index))
            #expect(Self.turn(from: 90, to: course) < 8, "index \(index)")
        }
    }

    @Test func testStandingRunnerHasNoCourseAndKeepsTheHeading() throws {
        var points = Self.route(count: 60, bearing: 90)
        let last = try #require(points.last)
        // The runner stands for a minute at the end.
        for second in 0..<60 {
            points.append(RoutePoint(
                timestamp: last.timestamp.addingTimeInterval(Double(second + 1)),
                latitude: last.latitude,
                longitude: last.longitude,
                distanceFromStartMeters: last.distanceFromStartMeters,
                elapsedSeconds: last.elapsedSeconds + Double(second + 1)
            ))
        }
        let standing = Array(points[59...])
        #expect(RunnerFollowCamera.course(points: standing, index: 30) == nil)

        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        let movingAnswer = camera.target(points: points, index: 30, now: start)
        let moving = try #require(movingAnswer)
        let stoppedAnswer = camera.target(points: standing, index: 30, now: start + .seconds(1))
        let stopped = try #require(stoppedAnswer)

        #expect(stopped.heading == moving.heading)
    }

    /// The course at a stop on a corner has its ends before and after the
    /// stop, but the camera must not turn while the runner stands there.
    @Test func testStopAtACornerKeepsTheHeading() throws {
        let north = Self.route(count: 50, bearing: 0)
        let corner = try #require(north.last)
        func after(_ seconds: Double, east: Double) -> RoutePoint {
            RoutePoint(
                timestamp: corner.timestamp.addingTimeInterval(seconds),
                latitude: corner.latitude,
                longitude: corner.longitude + east / 111_320,
                distanceFromStartMeters: corner.distanceFromStartMeters + east,
                elapsedSeconds: corner.elapsedSeconds + seconds
            )
        }
        let standing = (1...60).map { after(Double($0), east: 0) }
        let east = (1...50).map { after(60 + Double($0), east: Double($0) * 3) }
        let points = north + standing + east
        #expect(RunnerFollowCamera.course(points: points, index: 80) != nil)

        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        var headings: [Double] = []
        for index in 52...107 {
            let answer = camera.target(points: points, index: index, now: start + .seconds(index))
            headings.append(try #require(answer?.heading))
        }

        #expect(Set(headings).count == 1)
        let onwardAnswer = camera.target(points: points, index: 125, now: start + .seconds(200))
        #expect(try #require(onwardAnswer?.heading) != headings.last)
    }

    /// A right-angle corner turns the camera over several targets, never by
    /// more than part of the angle in one.
    @Test func testHeadingTurnsSmoothlyThroughACorner() throws {
        let north = Self.route(count: 100, bearing: 0)
        let corner = try #require(north.last)
        let east = Self.route(count: 100, bearing: 90).dropFirst().map { point in
            RoutePoint(
                timestamp: corner.timestamp.addingTimeInterval(point.elapsedSeconds),
                latitude: corner.latitude + point.latitude,
                longitude: corner.longitude + point.longitude,
                distanceFromStartMeters: corner.distanceFromStartMeters + point.distanceFromStartMeters,
                elapsedSeconds: corner.elapsedSeconds + point.elapsedSeconds
            )
        }
        let points = north + east
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        var headings: [Double] = []

        // One point each 250 ms: every tick gives a target.
        for index in 40..<160 {
            let now = start + .milliseconds((index - 40) * 250)
            let targetAnswer = camera.target(points: points, index: index, now: now, playbackSpeed: 4)
            let target = try #require(targetAnswer)
            headings.append(try #require(target.heading))
        }

        #expect(Self.turn(from: 0, to: try #require(headings.first)) < 1)
        #expect(Self.turn(from: 90, to: try #require(headings.last)) < 1)
        let largestStep = zip(headings, headings.dropFirst()).map { Self.turn(from: $0, to: $1) }.max()
        #expect(try #require(largestStep) < 15)
    }

    @Test func testSmoothingTakesTheShorterWayAcrossNorth() {
        let smoothed = RunnerFollowCamera.smoothed(from: 350, to: 10, factor: 0.5)

        #expect(abs(smoothed - 0) < 0.001 || abs(smoothed - 360) < 0.001)
        #expect(RunnerFollowCamera.smoothed(from: nil, to: 123, factor: 0.5) == 123)
        #expect(abs(RunnerFollowCamera.smoothed(from: 10, to: 350, factor: 0.25) - 5) < 0.001)
    }

    @Test func testBearingOfTheFourDirections() {
        func bearing(toLatitude latitude: Double, longitude: Double) -> Double {
            RunnerFollowCamera.bearing(fromLatitude: 0, longitude: 0, toLatitude: latitude, longitude: longitude)
        }

        #expect(abs(bearing(toLatitude: 0.001, longitude: 0) - 0) < 0.001)
        #expect(abs(bearing(toLatitude: 0, longitude: 0.001) - 90) < 0.001)
        #expect(abs(bearing(toLatitude: -0.001, longitude: 0) - 180) < 0.001)
        #expect(abs(bearing(toLatitude: 0, longitude: -0.001) - 270) < 0.001)
    }

    // MARK: - 2D view and map style

    /// Following keeps a close zoom that the user chose, and zooms in from
    /// the view of the whole route.
    @Test func testCameraDistanceKeepsACloseZoomOnly() {
        #expect(RunnerFollowCamera.cameraDistance(current: 400) == 400)
        #expect(RunnerFollowCamera.cameraDistance(current: 6_000) == 6_000)
        #expect(RunnerFollowCamera.cameraDistance(current: 40_000) == 1_200)
        #expect(RunnerFollowCamera.cameraDistance(current: nil) == 1_200)
        #expect(RunnerFollowCamera.cameraDistance(current: .nan) == 1_200)
        #expect(RunnerFollowCamera.cameraDistance(current: 0) == 1_200)
    }

    @Test func testRegionHoldsOnlyThePointsInItsMiddle() {
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 10, longitude: 20),
            span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 2)
        )

        #expect(region.holdsInMiddle(CLLocationCoordinate2D(latitude: 10.29, longitude: 20.59)))
        #expect(!region.holdsInMiddle(CLLocationCoordinate2D(latitude: 10.31, longitude: 20)))
        #expect(!region.holdsInMiddle(CLLocationCoordinate2D(latitude: 10, longitude: 19.39)))
    }

    @Test func testMapStyleChoiceIsSavedByItsRawValue() {
        #expect(RouteMapStyleChoice.allCases.map(\.rawValue) == ["standard", "satellite", "hybrid"])
        #expect(RouteMapStyleChoice.storageKey == "routeMapStyle")
        #expect(RouteMapStyleChoice(rawValue: "unknown") == nil)
        #expect(!RouteMapStyleChoice.standard.showsImagery)
        #expect(RouteMapStyleChoice.satellite.showsImagery)
        #expect(RouteMapStyleChoice.hybrid.showsImagery)
        #expect(RouteMapStyleChoice.standard.extraLineWidth == 0)
        #expect(RouteMapStyleChoice.satellite.extraLineWidth > 0)
    }

    @Test func testEveryMapStyleHasADistinctViewMenuCommand() {
        let commands = RouteMapStyleChoice.allCases.map(CommandRegistry.mapStyleCommand(for:))

        #expect(Set(commands).count == RouteMapStyleChoice.allCases.count)
        for (style, id) in zip(RouteMapStyleChoice.allCases, commands) {
            let command = CommandRegistry.definition(for: id)
            #expect(command.menu == "View")
            #expect(command.menuTitle == style.displayName)
        }
        #expect(CommandRegistry.definition(for: .mapFollowRunner).menu == "View")
        #expect(CommandRegistry.definition(for: .mapFollowRunner).workspace == .workout)
    }
}
