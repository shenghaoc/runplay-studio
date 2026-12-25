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

    /// Replay ticks 30 times a second; the camera gets four targets a second.
    @Test func testThirtyTicksASecondGiveFourTargetsASecond() {
        let points = Self.route(count: 400, bearing: 90)
        var camera = RunnerFollowCamera()
        let start = ContinuousClock.now
        var targets = 0

        for tick in 0..<300 {
            let now = start + .milliseconds(tick * 1_000 / 30)
            if camera.target(points: points, index: tick, now: now) != nil {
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
        let backwardAnswer = camera.target(points: points, index: 1_499, now: start + .milliseconds(20))
        let backward = try #require(backwardAnswer)

        #expect(forward.isJump)
        #expect(backward.isJump)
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
            if let target = camera.target(points: points, index: tick * 8 / 30, now: now) {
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
            let targetAnswer = camera.target(points: points, index: index, now: now)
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
