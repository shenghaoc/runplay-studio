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

    /// Distances are on the WGS-84 ellipsoid, not a sphere: a degree of
    /// latitude is shorter at the equator than near a pole, and a degree of
    /// longitude at the equator is longer than either. Each reference is the
    /// published WGS-84 geodesic length.
    func testDegreeLengthsFollowTheEllipsoid() {
        let equatorLatitude = GeoDistance.distanceMeters(fromLat: 0, lon: 0, toLat: 1, lon: 0)
        let polarLatitude = GeoDistance.distanceMeters(fromLat: 89, lon: 0, toLat: 90, lon: 0)
        let equatorLongitude = GeoDistance.distanceMeters(fromLat: 0, lon: 0, toLat: 0, lon: 1)
        XCTAssertEqual(equatorLatitude, 110_574.4, accuracy: 0.1)
        XCTAssertEqual(polarLatitude, 111_693.9, accuracy: 0.1)
        XCTAssertEqual(equatorLongitude, 111_319.5, accuracy: 0.1)
    }

    func testDistanceIsSymmetricAndCrossesTheAntimeridian() {
        let forward = GeoDistance.distanceMeters(fromLat: 37.7749, lon: -122.4194, toLat: 34.0522, lon: -118.2437)
        let reverse = GeoDistance.distanceMeters(fromLat: 34.0522, lon: -118.2437, toLat: 37.7749, lon: -122.4194)
        // Core Location's two directions can differ in the last bit.
        XCTAssertEqual(forward, reverse, accuracy: 1e-6)
        // San Francisco to Los Angeles on the WGS-84 ellipsoid.
        XCTAssertEqual(forward, 559_042, accuracy: 1)
        // 0.001 degree of longitude across the antimeridian, not 359.999 degrees.
        let across = GeoDistance.distanceMeters(fromLat: 0, lon: 179.9995, toLat: 0, lon: -179.9995)
        XCTAssertEqual(across, 111.3195, accuracy: 0.001)
    }

    func testTinySeparationStaysPositive() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 37.7749, lon: -122.4194, toLat: 37.7749 + 1e-9, lon: -122.4194
        )
        XCTAssertGreaterThan(distance, 0)
        XCTAssertLessThan(distance, 0.001)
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
