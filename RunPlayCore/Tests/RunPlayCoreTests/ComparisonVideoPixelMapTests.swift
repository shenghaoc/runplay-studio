import CoreGraphics
import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ComparisonVideoPixelMapTests {
    @Test func testExactPointAndInterpolation() {
        let map = ComparisonVideoRoutePixelMap(samples: [
            sample(id: 0, distance: 0, x: 0, y: 0, segment: 0),
            sample(id: 1, distance: 100, x: 100, y: 0, segment: 0),
            sample(id: 2, distance: 200, x: 200, y: 0, segment: 0),
        ])
        #expect(abs((map.pixel(atDistanceMeters: 0)?.x ?? -1) - 0) <= 1e-9)
        #expect(abs((map.pixel(atDistanceMeters: 50)?.x ?? -1) - 50) <= 1e-9)
        #expect(abs((map.pixel(atDistanceMeters: 200)?.x ?? -1) - 200) <= 1e-9)
    }

    @Test func testNoCrossSegmentInterpolation() {
        let map = ComparisonVideoRoutePixelMap(samples: [
            sample(id: 0, distance: 0, x: 0, y: 0, segment: 0),
            sample(id: 1, distance: 100, x: 100, y: 0, segment: 0),
            // Gap / new segment starts at 200 with a jump in pixel space.
            sample(id: 2, distance: 200, x: 500, y: 50, segment: 1),
            sample(id: 3, distance: 300, x: 600, y: 50, segment: 1),
        ])
        // Midway between segment boundary samples should not invent a bridge.
        let pixel = map.pixel(atDistanceMeters: 150)
        #expect(abs((pixel?.x ?? -1) - 100) <= 1e-9)
    }

    @Test func testPreferredSegmentFallback() {
        let map = ComparisonVideoRoutePixelMap(samples: [
            sample(id: 0, distance: 0, x: 10, y: 10, segment: 0),
            sample(id: 1, distance: 100, x: 20, y: 20, segment: 0),
            sample(id: 2, distance: 200, x: 90, y: 90, segment: 1),
        ])
        let position = ComparisonVideoRoutePosition(
            routePointID: nil,
            routePointIndex: 2,
            routeSegmentIndex: 1,
            distanceMeters: 150
        )
        // 150 m lies between samples of two segments. The position prefers
        // segment 1, so its nearest sample wins over the earlier boundary
        // sample (20, 20) that a lookup with no preference returns.
        #expect(map.pixel(for: position) == CGPoint(x: 90, y: 90))
        #expect(map.pixel(atDistanceMeters: 150) == CGPoint(x: 20, y: 20))
    }

    @Test func testEmptyMapReturnsNil() {
        let map = ComparisonVideoRoutePixelMap(samples: [])
        #expect(map.pixel(atDistanceMeters: 10) == nil)
    }

    private func sample(
        id: Int,
        distance: Double,
        x: CGFloat,
        y: CGFloat,
        segment: Int
    ) -> ComparisonVideoPixelSample {
        ComparisonVideoPixelSample(
            routePointID: UUID(),
            routePointIndex: id,
            routeSegmentIndex: segment,
            distanceMeters: distance,
            point: CGPoint(x: x, y: y)
        )
    }
}
