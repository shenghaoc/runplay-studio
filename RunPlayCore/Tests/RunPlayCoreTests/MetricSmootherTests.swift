import Foundation
import Testing
@testable import RunPlayCore

@Suite struct MetricSmootherTests {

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
