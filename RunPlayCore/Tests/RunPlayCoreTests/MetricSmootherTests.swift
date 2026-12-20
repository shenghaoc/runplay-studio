import Foundation
import Testing
@testable import RunPlayCore

@Suite struct MetricSmootherTests {

    @Test func testMovingAveragePreservesLengthAndAveragesWindow() {
        let values = [1.0, 2.0, 3.0, 4.0, 5.0]
        let smoothed = MetricSmoother.movingAverage(values, windowSize: 3)

        #expect(smoothed.count == values.count)
        // Window centered at index 0: [1, 2]
        #expect(abs(smoothed[0] - 1.5) <= 1e-9)
        // Window centered at index 2: [2, 3, 4]
        #expect(abs(smoothed[2] - 3.0) <= 1e-9)
        // Window centered at index 4: [4, 5]
        #expect(abs(smoothed[4] - 4.5) <= 1e-9)
    }

    @Test func testMovingAverageShortSeriesIsUnchanged() {
        #expect(MetricSmoother.movingAverage([], windowSize: 5) == [])
        #expect(MetricSmoother.movingAverage([7.0], windowSize: 5) == [7.0])
    }

    @Test func testSmoothPowerPreservesAlignmentAndSegments() {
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

        #expect(smoothed.count == 4)
        // The window of 5 reaches every point, but smoothing never crosses the
        // segment boundary at index 2: across it, each value would be 400.
        #expect(smoothed[0] == 300)
        #expect(smoothed[1] == 300)
        #expect(smoothed[2] == 600)
        // Invalid power (outside the plausible range) stays nil.
        #expect(smoothed[3] == nil)
    }
}
