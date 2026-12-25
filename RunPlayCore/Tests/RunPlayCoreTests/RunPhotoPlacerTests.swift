import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RunPhotoPlacerTests {
    private static let start = Date(timeIntervalSince1970: 1_780_000_000)

    private static func point(_ index: Int, latitude: Double) -> RoutePoint {
        let step = Double(index)
        return RoutePoint(
            timestamp: start.addingTimeInterval(step * 10),
            latitude: latitude,
            longitude: 103.8000,
            distanceFromStartMeters: step * 33.2,
            elapsedSeconds: step * 10
        )
    }

    /// A straight route north: one point every 10 s and about 33 m.
    private static func route(count: Int = 61) -> [RoutePoint] {
        var points: [RoutePoint] = []
        for index in 0..<count {
            points.append(point(index, latitude: 1.3000 + Double(index) * 0.0003))
        }
        return points
    }

    /// Out along a line and back along the same line.
    private static func outAndBack() -> [RoutePoint] {
        var points = route(count: 31)
        for step in 1...30 {
            points.append(point(30 + step, latitude: points[30 - step].latitude))
        }
        return points
    }

    private func place(
        coordinate: RunPhotoMetadata.Coordinate? = nil,
        time: RunPhotoCaptureTime? = nil,
        on points: [RoutePoint] = route(),
        offset: Int? = nil
    ) -> RunPhotoPlacer.Result {
        RunPhotoPlacer.place(
            RunPhotoMetadata(coordinate: coordinate, captureTime: time),
            on: points,
            recordedUTCOffsetSeconds: offset
        )
    }

    private func placement(_ result: RunPhotoPlacer.Result) -> RunPhotoPlacement? {
        if case .placed(let placement, _) = result { return placement }
        return nil
    }

    // MARK: - Location

    @Test func testAPhotoNearTheRouteGoesToTheNearestPoint() throws {
        // About 20 m east of point 20.
        let result = place(coordinate: .init(latitude: 1.3060, longitude: 103.80018))

        let placed = try #require(placement(result))
        #expect(placed.basis == .location)
        #expect(placed.distanceFromStartMeters == 20 * 33.2)
        // The marker sits on the route, not at the photo's own position.
        #expect(placed.longitude == 103.8000)
    }

    @Test func testAPhotoFarFromTheRouteIsNotPlacedByLocation() {
        // About 330 m east of the route, and no capture time.
        let result = place(coordinate: .init(latitude: 1.3060, longitude: 103.8030))

        #expect(result == .notPlaced(.farFromRoute))
    }

    /// On an out-and-back route two points are equally near. The capture
    /// time says which pass the photo belongs to.
    @Test func testCaptureTimeChoosesTheLapOnARouteThatPassesTwice() throws {
        let points = Self.outAndBack()
        let coordinate = RunPhotoMetadata.Coordinate(latitude: points[10].latitude, longitude: 103.8001)

        let onTheWayOut = place(coordinate: coordinate, time: .absolute(points[10].timestamp), on: points)
        let onTheWayBack = place(coordinate: coordinate, time: .absolute(points[50].timestamp), on: points)

        #expect(try #require(placement(onTheWayOut)).distanceFromStartMeters == 10 * 33.2)
        #expect(try #require(placement(onTheWayBack)).distanceFromStartMeters == 50 * 33.2)
        #expect(placement(onTheWayBack)?.basis == .location)
    }

    /// A capture time that points somewhere else on the route does not move
    /// a photo away from its own GPS position.
    @Test func testLocationWinsOverACaptureTimeElsewhere() throws {
        let points = Self.route()
        let result = place(
            coordinate: .init(latitude: points[5].latitude, longitude: 103.8000),
            time: .absolute(points[40].timestamp),
            on: points
        )

        #expect(try #require(placement(result)).distanceFromStartMeters == 5 * 33.2)
    }

    @Test func testAnInvalidCoordinateIsNoLocation() {
        let result = place(coordinate: .init(latitude: 95, longitude: 500))

        #expect(result == .notPlaced(.farFromRoute))
    }

    // MARK: - Time

    @Test func testAPhotoTakenDuringTheRunGoesToThatMoment() throws {
        let result = place(time: .absolute(Self.start.addingTimeInterval(204)))

        guard case .placed(let placed, let captureDate) = result else {
            Issue.record("not placed")
            return
        }
        #expect(placed.basis == .time)
        // 204 s is nearest to the point at 200 s.
        #expect(placed.distanceFromStartMeters == 20 * 33.2)
        #expect(captureDate == Self.start.addingTimeInterval(204))
    }

    @Test func testTheFirstAndLastMomentOfTheRunCount() {
        #expect(placement(place(time: .absolute(Self.start)))?.distanceFromStartMeters == 0)
        #expect(placement(place(time: .absolute(Self.start.addingTimeInterval(600))))?.distanceFromStartMeters == 60 * 33.2)
    }

    @Test func testAPhotoTakenBeforeOrAfterTheRunIsNotPlaced() {
        #expect(place(time: .absolute(Self.start.addingTimeInterval(-1))) == .notPlaced(.outsideRunTime))
        #expect(place(time: .absolute(Self.start.addingTimeInterval(601))) == .notPlaced(.outsideRunTime))
    }

    @Test func testFarFromTheRouteAndOutsideTheRunSaysBoth() {
        let result = place(
            coordinate: .init(latitude: 1.4, longitude: 103.9),
            time: .absolute(Self.start.addingTimeInterval(-3_600))
        )

        #expect(result == .notPlaced(.farFromRouteAndOutsideRunTime))
    }

    /// A photo taken during the run but somewhere else (a wrong GPS fix, or
    /// another person's photo) is still placed by its time.
    @Test func testTimePlacesAPhotoWhoseLocationIsFarAway() throws {
        let result = place(
            coordinate: .init(latitude: 1.4, longitude: 103.9),
            time: .absolute(Self.start.addingTimeInterval(300))
        )

        #expect(try #require(placement(result)).basis == .time)
    }

    @Test func testAPhotoWithNothingIsNotPlaced() {
        #expect(place() == .notPlaced(.noLocationOrTime))
    }

    @Test func testARunWithoutARouteTakesNoPhoto() {
        #expect(place(time: .absolute(Self.start), on: []) == .notPlaced(.noRoute))
    }

    // MARK: - Time zones

    /// A clock reading is the local time where the run was recorded.
    @Test func testAClockReadingUsesTheRunsUTCOffset() throws {
        // 300 s into the run, read on a clock at UTC+8.
        let reading = Self.start.addingTimeInterval(300 + 8 * 3_600)

        let result = place(time: .wallClock(reading), offset: 8 * 3_600)

        #expect(try #require(placement(result)).distanceFromStartMeters == 30 * 33.2)
    }

    @Test func testANegativeHalfHourOffsetIsApplied() throws {
        let offset = -(3 * 3_600 + 30 * 60)
        let reading = Self.start.addingTimeInterval(100 + Double(offset))

        let result = place(time: .wallClock(reading), offset: offset)

        #expect(try #require(placement(result)).distanceFromStartMeters == 10 * 33.2)
    }

    /// Without the run's offset a clock reading is not a moment in time. The
    /// placer does not try the Mac's time zone.
    @Test func testAClockReadingWithoutAnOffsetIsNotGuessed() {
        let reading = Self.start.addingTimeInterval(300)

        #expect(place(time: .wallClock(reading), offset: nil) == .notPlaced(.timeZoneUnknown))
    }

    @Test func testAnExplicitOffsetMakesAnAbsoluteTime() {
        let reading = Self.start.addingTimeInterval(9 * 3_600)

        let time = RunPhotoCaptureTime.from(wallClock: reading, utcOffsetSeconds: 9 * 3_600, gpsDate: nil)

        #expect(time == .absolute(Self.start))
    }

    /// The GPS fix is 40 s older than the photo. It gives the clock's UTC
    /// offset (+05:45), not the capture time.
    @Test func testTheGPSTimeGivesTheOffsetNotTheCaptureTime() {
        let offset = 5 * 3_600 + 45 * 60
        let reading = Self.start.addingTimeInterval(Double(offset))
        let fix = Self.start.addingTimeInterval(-40)

        let time = RunPhotoCaptureTime.from(wallClock: reading, utcOffsetSeconds: nil, gpsDate: fix)

        #expect(time == .absolute(Self.start))
    }

    @Test func testAnImpossibleGPSOffsetLeavesAClockReading() {
        let reading = Self.start
        let fix = Self.start.addingTimeInterval(-40 * 3_600)

        let time = RunPhotoCaptureTime.from(wallClock: reading, utcOffsetSeconds: nil, gpsDate: fix)

        #expect(time == .wallClock(reading))
    }

    @Test func testWithoutOffsetOrGPSTimeTheReadingStaysAClockReading() {
        #expect(RunPhotoCaptureTime.from(wallClock: Self.start, utcOffsetSeconds: nil, gpsDate: nil) == .wallClock(Self.start))
    }
}
