import XCTest
@testable import RunPlayCore

/// Behaviour coverage for the combined route-quality geometry bridge. The
/// golden digest in `RouteQualityGoldenTests` pins the full output.
final class RunPlayRouteQualityBridgeTests: XCTestCase {

    func testEmptyRoute() throws {
        let result = try RunPlayRouteQualityBridge.process(
            [],
            policy: .runningDefault,
            distancePolicy: .computeFromCoordinates,
            cancellationCheckStride: 2_048,
            isCancelled: { false }
        )
        XCTAssertTrue(result.routePoints.isEmpty)
        XCTAssertEqual(result.discardedCoordinatePointCount, 0)
        XCTAssertEqual(result.distanceSource, .coordinateDerived)
    }

    func testUUIDAndOptionalFieldRetention() throws {
        let id = UUID()
        let points = [
            RoutePoint(
                id: id,
                timestamp: Date(timeIntervalSinceReferenceDate: 100),
                latitude: 0,
                longitude: 0,
                altitudeMeters: 12,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                speedMetersPerSecond: 3,
                paceSecondsPerKilometer: 300,
                heartRateBPM: 140,
                cadence: 170,
                horizontalAccuracy: 5,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 101),
                latitude: 0.001,
                longitude: 0,
                altitudeMeters: 13,
                distanceFromStartMeters: 100,
                elapsedSeconds: 1,
                speedMetersPerSecond: 3.1,
                heartRateBPM: 141,
                cadence: 171,
                horizontalAccuracy: 6,
                routeSegmentIndex: 0
            ),
        ]
        let result = try RunPlayRouteQualityBridge.process(
            points,
            policy: .runningDefault,
            distancePolicy: .computeFromCoordinates,
            cancellationCheckStride: 2_048,
            isCancelled: { false }
        )
        XCTAssertEqual(result.routePoints.first?.id, id)
        XCTAssertEqual(result.routePoints.first?.altitudeMeters, 12)
        XCTAssertEqual(result.routePoints.first?.heartRateBPM, 140)
        XCTAssertEqual(result.routePoints.first?.cadence, 170)
        XCTAssertEqual(result.routePoints.first?.horizontalAccuracy, 5)
        XCTAssertEqual(
            result.routePoints.first?.timestamp.timeIntervalSinceReferenceDate ?? -1,
            100,
            accuracy: 0
        )
    }

    func testCancellationDuringConversion() {
        let points = makeStraightRoute(count: 100, stepMeters: 5)
        XCTAssertThrowsError(
            try RunPlayRouteQualityBridge.process(
                points,
                policy: .runningDefault,
                distancePolicy: .computeFromCoordinates,
                cancellationCheckStride: 8,
                isCancelled: { true }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - Helpers

    private func makeStraightRoute(
        count: Int,
        stepMeters: Double
    ) -> [RoutePoint] {
        (0..<count).map { index in
            let metres = stepMeters * Double(index)
            return RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index)),
                latitude: metres / 111_132.0,
                longitude: 0,
                distanceFromStartMeters: 0,
                elapsedSeconds: Double(index),
                routeSegmentIndex: 0
            )
        }
    }
}
