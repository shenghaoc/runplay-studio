import Foundation
import Testing
@testable import RunPlayCore

@Suite struct PersonalHeatmapProjectionTests {

    @Test func testNonFiniteInputRejected() {
        #expect(PersonalHeatmapProjection.unproject(x: .nan, y: 0) == nil)
        #expect(PersonalHeatmapProjection.unproject(x: 0, y: .infinity) == nil)
        #expect(PersonalHeatmapProjection.cellBounds(id: PersonalHeatmapCellID(x: 0, y: 0), cellSizeMeters: 0) == nil)
    }

    @Test func testUnprojectClampsLatitudeAndNormalizesLongitude() {
        let world = PersonalHeatmapProjection.halfWorldMeters
        let north = PersonalHeatmapProjection.unproject(x: 0, y: world * 2)!
        #expect(abs(north.latitude - PersonalHeatmapProjection.maxLatitudeDegrees) <= 1e-9)
        let wrapped = PersonalHeatmapProjection.unproject(x: world * 1.5, y: 0)!
        #expect(abs(wrapped.longitude - (-90)) <= 1e-9)
    }

    private static let cellIDs: [PersonalHeatmapCellID] = [
        PersonalHeatmapCellID(x: 0, y: 0),
        PersonalHeatmapCellID(x: -3, y: -7),
        PersonalHeatmapCellID(x: 400_000, y: 30_000),
    ]

    @Test(arguments: PersonalHeatmapProjectionTests.cellIDs)
    func testCellBoundsAreOrderedAndOneCellWide(id: PersonalHeatmapCellID) {
        let cellSize: Double = 50
        let bounds = PersonalHeatmapProjection.cellBounds(id: id, cellSizeMeters: cellSize)!
        #expect(bounds.minLatitude < bounds.maxLatitude)
        #expect(bounds.minLongitude < bounds.maxLongitude)
        let widthDegrees = bounds.maxLongitude - bounds.minLongitude
        #expect(abs(widthDegrees - (cellSize / PersonalHeatmapProjection.halfWorldMeters * 180)) <= 1e-9)
    }
}
