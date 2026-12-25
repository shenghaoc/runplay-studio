import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Studio's `MetricChartDataBuilder` and `MetricChartXDomain`. The other
/// `ChartSelectionMapper` tests are in RunPlayCoreTests, with the type they test.
@Suite struct ChartSelectionMapperTests {

    // MARK: - Elevation chart data

    @Test func testElevationChartDataKeepsDistanceAlignmentAndBreaksAtGaps() {
        let start = Date()
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 100, distanceFromStartMeters: 0, elapsedSeconds: 0, routeSegmentIndex: 0),
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: nil, distanceFromStartMeters: 10, elapsedSeconds: 1, routeSegmentIndex: 0),
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 102, distanceFromStartMeters: 20, elapsedSeconds: 2, routeSegmentIndex: 0),
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 200, distanceFromStartMeters: 20, elapsedSeconds: 3, routeSegmentIndex: 1),
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 201, distanceFromStartMeters: 30, elapsedSeconds: 4, routeSegmentIndex: 1)
        ]
        let profile = ElevationProfile(routePoints: points)

        let data = MetricChartDataBuilder.build(
            routePoints: points,
            values: MetricChartDataBuilder.elevationValues(
                routePoints: points,
                profile: profile
            )
        )

        #expect(data.map(\.id) == [0, 2, 3, 4])
        #expect(data.map(\.distanceKm) == [0, 0.02, 0.02, 0.03])
        #expect(data.map(\.seriesID) == [1, 2, 3, 3])
    }

    @Test func testElevationChartRejectsStaleProfileAlignment() {
        let points = createSamplePoints(count: 3, totalDistance: 100)
        let stalePoints = createSamplePoints(count: 3, totalDistance: 100)
        let staleProfile = ElevationProfile(routePoints: stalePoints)

        let values = MetricChartDataBuilder.elevationValues(
            routePoints: points,
            profile: staleProfile
        )
        let data = MetricChartDataBuilder.build(routePoints: points, values: values)

        #expect(values.count == points.count)
        #expect(values.allSatisfy { $0 == nil })
        #expect(data.isEmpty)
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
                elapsedSeconds: fraction * totalDistance / 3.0 // 3 m/s
            )
        }
    }

    // MARK: - Chart Domain

    /// The drag reads its position from the chart's fixed domain, so every
    /// position the plot can report is a distance on the route.
    @Test func testEveryPositionInTheChartDomainIsADistanceOnTheRoute() throws {
        let total = 41_970.0
        let domain = MetricChartXDomain.kilometers(totalDistanceMeters: total)
        for positionKm in stride(from: domain.lowerBound, through: domain.upperBound, by: domain.upperBound / 8) {
            let distance = try #require(ChartSelectionMapper.distanceForChartPosition(
                positionKm: positionKm,
                totalDistanceMeters: total
            ))
            #expect(abs(distance - (positionKm * 1_000)) <= 0.001)
        }
    }
}
