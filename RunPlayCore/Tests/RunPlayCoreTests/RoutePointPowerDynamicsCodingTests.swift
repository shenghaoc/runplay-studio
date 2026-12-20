import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RoutePointPowerDynamicsCodingTests {
    @Test func testLegacySnapshotWithoutPowerOrDynamicsDecodesWithNilOptionals() throws {
        // A snapshot written before power/dynamics fields existed carries no
        // matching keys; every new optional must decode as nil.
        let legacyJSON = """
        {
          "id": "51D6F2C6-4C4A-4E14-9E1B-BA1F5A0D3E7B",
          "timestamp": 700000000,
          "latitude": 1.25,
          "longitude": -103.5,
          "distanceFromStartMeters": 100,
          "elapsedSeconds": 25,
          "heartRateBPM": 150,
          "cadence": 178,
          "routeSegmentIndex": 1
        }
        """
        let data = try #require(legacyJSON.data(using: .utf8))

        let point = try JSONDecoder().decode(RoutePoint.self, from: data)

        #expect(point.powerWatts == nil)
        #expect(point.groundContactTimeMilliseconds == nil)
        #expect(point.verticalOscillationMillimeters == nil)
        #expect(point.verticalRatioPercent == nil)
        #expect(point.stanceTimeBalancePercent == nil)
        #expect(point.stepLengthMeters == nil)
        #expect(point.heartRateBPM == 150)
        #expect(point.routeSegmentIndex == 1)
    }


    @Test func testPowerAndDynamicsFieldsRoundTripThroughCodable() throws {
        let point = RoutePoint(
            timestamp: Date(timeIntervalSinceReferenceDate: 700_000_100.5),
            latitude: 1.5,
            longitude: -103.75,
            powerWatts: 242.5,
            groundContactTimeMilliseconds: 249.25,
            verticalOscillationMillimeters: 9.25,
            verticalRatioPercent: 6.125,
            stanceTimeBalancePercent: 50.25,
            stepLengthMeters: 1.075,
            routeSegmentIndex: 2
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(
            RoutePoint.self,
            from: encoder.encode(point)
        )

        #expect(decoded.powerWatts == 242.5)
        #expect(decoded.groundContactTimeMilliseconds == 249.25)
        #expect(decoded.verticalOscillationMillimeters == 9.25)
        #expect(decoded.verticalRatioPercent == 6.125)
        #expect(decoded.stanceTimeBalancePercent == 50.25)
        #expect(decoded.stepLengthMeters == 1.075)
        #expect(decoded.routeSegmentIndex == 2)
    }

    @Test func testInterpolationCarriesPowerAndDynamicsFields() throws {
        let points = [
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 0),
                latitude: 1.0,
                longitude: 1.0,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                powerWatts: 200,
                groundContactTimeMilliseconds: 240,
                verticalOscillationMillimeters: 8,
                verticalRatioPercent: 5,
                stanceTimeBalancePercent: 48,
                stepLengthMeters: 1
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 100),
                latitude: 1.001,
                longitude: 1.001,
                distanceFromStartMeters: 150,
                elapsedSeconds: 100,
                powerWatts: 300,
                groundContactTimeMilliseconds: 260,
                verticalOscillationMillimeters: 10,
                verticalRatioPercent: 7,
                stanceTimeBalancePercent: 52,
                stepLengthMeters: 1.2
            )
        ]

        let midpoint = try #require(RoutePointInterpolator.point(at: 75, in: points))

        #expect(midpoint.powerWatts == 250)
        #expect(midpoint.groundContactTimeMilliseconds == 250)
        #expect(midpoint.verticalOscillationMillimeters == 9)
        #expect(midpoint.verticalRatioPercent == 6)
        #expect(midpoint.stanceTimeBalancePercent == 50)
        #expect(abs((midpoint.stepLengthMeters ?? 0) - 1.1) <= 0.0001)
    }

    @Test func testInterpolationKeepsMissingPowerNilAtEndpoints() throws {
        let points = [
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 0),
                latitude: 1.0,
                longitude: 1.0,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 100),
                latitude: 1.001,
                longitude: 1.001,
                distanceFromStartMeters: 150,
                elapsedSeconds: 100,
                powerWatts: 280,
                groundContactTimeMilliseconds: 250
            )
        ]

        let start = try #require(RoutePointInterpolator.point(at: 0, in: points))
        let end = try #require(RoutePointInterpolator.point(at: 150, in: points))
        let middle = try #require(RoutePointInterpolator.point(at: 75, in: points))

        #expect(start.powerWatts == nil)
        #expect(end.powerWatts == 280)
        #expect(end.groundContactTimeMilliseconds == 250)
        #expect(middle.powerWatts == nil, "A half-known optional stays unknown")
    }
}
