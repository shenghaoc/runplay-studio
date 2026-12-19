import XCTest
@testable import RunPlayCore

final class MetricSmootherTests: XCTestCase {

    func testMovingAveragePreservesLengthAndAveragesWindow() {
        let values = [1.0, 2.0, 3.0, 4.0, 5.0]
        let smoothed = MetricSmoother.movingAverage(values, windowSize: 3)

        XCTAssertEqual(smoothed.count, values.count)
        // Window centered at index 0: [1, 2]
        XCTAssertEqual(smoothed[0], 1.5, accuracy: 1e-9)
        // Window centered at index 2: [2, 3, 4]
        XCTAssertEqual(smoothed[2], 3.0, accuracy: 1e-9)
        // Window centered at index 4: [4, 5]
        XCTAssertEqual(smoothed[4], 4.5, accuracy: 1e-9)
    }

    func testMovingAverageShortSeriesIsUnchanged() {
        XCTAssertEqual(MetricSmoother.movingAverage([], windowSize: 5), [])
        XCTAssertEqual(MetricSmoother.movingAverage([7.0], windowSize: 5), [7.0])
    }

    func testSmoothPowerPreservesAlignmentAndSegments() {
        let points = [
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 0),
                latitude: 1, longitude: 1,
                powerWatts: 200, routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 10),
                latitude: 1.0001, longitude: 1,
                powerWatts: 400, routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 20),
                latitude: 5.0001, longitude: 1,
                powerWatts: 600, routeSegmentIndex: 1
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: 30),
                latitude: 5.0002, longitude: 1,
                powerWatts: 1_000_000, routeSegmentIndex: 1
            )
        ]

        let smoothed = MetricSmoother.smoothPower(from: points, windowSize: 5)

        XCTAssertEqual(smoothed.count, 4)
        // The window of 5 reaches every point, but smoothing never crosses the
        // segment boundary at index 2: across it, each value would be 400.
        XCTAssertEqual(smoothed[0], 300)
        XCTAssertEqual(smoothed[1], 300)
        XCTAssertEqual(smoothed[2], 600)
        // Invalid power (outside the plausible range) stays nil.
        XCTAssertNil(smoothed[3])
    }
}
