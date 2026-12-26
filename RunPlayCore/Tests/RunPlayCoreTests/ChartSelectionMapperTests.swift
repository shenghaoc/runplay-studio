import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ChartSelectionMapperTests {

    // MARK: - Distance Mapping

    /// The start, the end, and a position clamped from before the start and from after the end.
    @Test(arguments: [(0.0, 0.0), (5.0, 5_000.0), (-1.0, 0.0), (10.0, 5_000.0)])
    func testDistanceForChartPosition(positionKm: Double, expectedMeters: Double) throws {
        let distance = ChartSelectionMapper.distanceForChartPosition(
            positionKm: positionKm,
            totalDistanceMeters: 5000
        )
        #expect(try abs(#require(distance) - expectedMeters) <= 0.1)
    }

    @Test func testDistanceForChartPositionHandlesNaN() {
        let distance = ChartSelectionMapper.distanceForChartPosition(
            positionKm: Double.nan,
            totalDistanceMeters: 5000
        )
        #expect(distance == nil)
    }

    // MARK: - Route Point by Distance

    @Test func testNearestRoutePointByDistanceAtStart() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.nearestRoutePointIndex(forDistance: 0, in: points)

        #expect(index != nil)
        #expect(index == 0)
    }

    @Test func testNearestRoutePointByDistanceAtEnd() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.nearestRoutePointIndex(forDistance: 5000, in: points)

        #expect(index != nil)
        if let idx = index {
            #expect(abs(points[idx].distanceFromStartMeters - 5000) <= 110)
        }
    }

    @Test func testNearestRoutePointByDistanceEmptyArray() {
        let index = ChartSelectionMapper.nearestRoutePointIndex(forDistance: 1000, in: [])
        #expect(index == nil)
    }

    @Test func testNearestRoutePointByDistanceHandlesNaN() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.nearestRoutePointIndex(forDistance: Double.nan, in: points)

        #expect(index == nil, "NaN distance should return nil")
    }

    // MARK: - Route Point by Elapsed Time

    @Test func testNearestRoutePointByTimeNormalCase() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.nearestRoutePointIndex(forElapsedTime: 500, in: points)

        #expect(index != nil)
        if let idx = index {
            #expect(abs(points[idx].elapsedSeconds - 500) <= 25)
        }
    }

    @Test func testNearestRoutePointByTimeAtStart() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.nearestRoutePointIndex(forElapsedTime: 0, in: points)

        #expect(index != nil)
        #expect(index == 0)
    }

    @Test func testNearestRoutePointByTimeEmptyArray() {
        let index = ChartSelectionMapper.nearestRoutePointIndex(forElapsedTime: 100, in: [])
        #expect(index == nil)
    }

    // MARK: - Chart Position to Route Point

    @Test func testRoutePointIndexForChartPosition() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.routePointIndex(forChartPositionKm: 2.5, in: points)

        #expect(index != nil)
        if let idx = index {
            #expect(abs(points[idx].distanceFromStartMeters - 2500) <= 110)
        }
    }

    @Test func testRoutePointIndexForInvalidChartPositionReturnsNil() {
        let points = createSamplePoints(count: 50, totalDistance: 5000)
        let index = ChartSelectionMapper.routePointIndex(forChartPositionKm: Double.nan, in: points)

        #expect(index == nil)
    }

    // MARK: - Helpers

    private func createSamplePoints(count: Int, totalDistance: Double) -> [RoutePoint] {
        (0..<count).map { i in
            let fraction = Double(i) / Double(count - 1)
            return RoutePoint(
                timestamp: Date(),
                latitude: 37.7749 + fraction * 0.01,
                longitude: -122.4194,
                altitudeMeters: 10 + fraction * 20,
                distanceFromStartMeters: fraction * totalDistance,
                elapsedSeconds: fraction * totalDistance / 3.0 // ~3 m/s pace
            )
        }
    }
}
