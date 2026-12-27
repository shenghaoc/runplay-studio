import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ChartSelectionMapperTests {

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
}
