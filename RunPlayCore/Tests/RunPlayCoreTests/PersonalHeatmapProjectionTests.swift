import XCTest
@testable import RunPlayCore

final class PersonalHeatmapProjectionTests: XCTestCase {

    func testNonFiniteInputRejected() {
        XCTAssertNil(PersonalHeatmapProjection.unproject(x: .nan, y: 0))
        XCTAssertNil(PersonalHeatmapProjection.unproject(x: 0, y: .infinity))
        XCTAssertNil(PersonalHeatmapProjection.cellBounds(id: PersonalHeatmapCellID(x: 0, y: 0), cellSizeMeters: 0))
    }

    func testUnprojectClampsLatitudeAndNormalizesLongitude() {
        let world = PersonalHeatmapProjection.halfWorldMeters
        let north = PersonalHeatmapProjection.unproject(x: 0, y: world * 2)!
        XCTAssertEqual(north.latitude, PersonalHeatmapProjection.maxLatitudeDegrees, accuracy: 1e-9)
        let wrapped = PersonalHeatmapProjection.unproject(x: world * 1.5, y: 0)!
        XCTAssertEqual(wrapped.longitude, -90, accuracy: 1e-9)
    }

    func testCellBoundsAreOrderedAndOneCellWide() {
        let cellSize: Double = 50
        for id in [PersonalHeatmapCellID(x: 0, y: 0), PersonalHeatmapCellID(x: -3, y: -7), PersonalHeatmapCellID(x: 400_000, y: 30_000)] {
            let bounds = PersonalHeatmapProjection.cellBounds(id: id, cellSizeMeters: cellSize)!
            XCTAssertLessThan(bounds.minLatitude, bounds.maxLatitude)
            XCTAssertLessThan(bounds.minLongitude, bounds.maxLongitude)
            let widthDegrees = bounds.maxLongitude - bounds.minLongitude
            XCTAssertEqual(widthDegrees, cellSize / PersonalHeatmapProjection.halfWorldMeters * 180, accuracy: 1e-9)
        }
    }
}
