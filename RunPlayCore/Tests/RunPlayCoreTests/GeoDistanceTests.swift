import Testing
import XCTest
@testable import RunPlayCore

final class GeoDistanceTests: XCTestCase {

    // MARK: - Known Distance Tests

    func testDistanceBetweenSamePointIsZero() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 37.7749, lon: -122.4194,
            toLat: 37.7749, lon: -122.4194
        )
        XCTAssertEqual(distance, 0, accuracy: 0.001)
    }

    func testDistanceOneDegreeLatitude() {
        // One degree of latitude is approximately 111 km
        let distance = GeoDistance.distanceMeters(
            fromLat: 0, lon: 0,
            toLat: 1, lon: 0
        )
        XCTAssertGreaterThan(distance, 110_000)
        XCTAssertLessThan(distance, 112_000)
    }

    func testDistanceEquatorOneDegreeLongitude() {
        // At the equator, one degree of longitude is approximately 111 km
        let distance = GeoDistance.distanceMeters(
            fromLat: 0, lon: 0,
            toLat: 0, lon: 1
        )
        XCTAssertGreaterThan(distance, 110_000)
        XCTAssertLessThan(distance, 112_000)
    }

    // MARK: - Coordinate Validation

    func testValidCoordinateAccepted() {
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 37.7749, lon: -122.4194))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: -90, lon: -180))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 90, lon: 180))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 0, lon: 0))
    }
}

@Suite struct GeoDistanceCaseTests {
    /// One former test: its name and the coordinate pairs it checks.
    struct DistanceRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let fromLat: Double, fromLon: Double, toLat: Double, toLon: Double
    }

    // One case for each guard: first coordinate invalid, second coordinate invalid.
    // Which values are invalid is `isValidCoordinate`'s rule, tested below.
    @Test(arguments: [
        DistanceRow(testDescription: "testInvalidLatitudeReturnsZero", fromLat: 91, fromLon: 0, toLat: 0, toLon: 0),
        DistanceRow(testDescription: "testInvalidLongitudeReturnsZero", fromLat: 0, fromLon: 0, toLat: 0, toLon: 181),
    ])
    func invalidCoordinateDistanceIsZero(_ row: DistanceRow) {
        let distance = GeoDistance.distanceMeters(
            fromLat: row.fromLat, lon: row.fromLon,
            toLat: row.toLat, lon: row.toLon
        )
        #expect(distance == 0)
    }

    struct CoordinateRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let coordinates: [(lat: Double, lon: Double)]
    }

    @Test(arguments: [
        // The first values outside the inclusive range.
        CoordinateRow(
            testDescription: "testInvalidLatitudeRejected",
            coordinates: [(90.0.nextUp, 0), ((-90.0).nextDown, 0)]
        ),
        CoordinateRow(
            testDescription: "testInvalidLongitudeRejected",
            coordinates: [(0, 180.0.nextUp), (0, (-180.0).nextDown)]
        ),
        CoordinateRow(
            testDescription: "testNaNCoordinateRejected",
            coordinates: [(.nan, 0), (0, .nan)]
        ),
    ])
    func invalidCoordinatesRejected(_ row: CoordinateRow) {
        for coordinate in row.coordinates {
            #expect(!GeoDistance.isValidCoordinate(lat: coordinate.lat, lon: coordinate.lon))
        }
    }
}
