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

    // MARK: - Invalid Coordinate Tests

    // One test for each guard: first coordinate invalid, second coordinate invalid.
    // Which values are invalid is `isValidCoordinate`'s rule, tested below.

    func testInvalidLatitudeReturnsZero() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 91, lon: 0,
            toLat: 0, lon: 0
        )
        XCTAssertEqual(distance, 0)
    }

    func testInvalidLongitudeReturnsZero() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 0, lon: 0,
            toLat: 0, lon: 181
        )
        XCTAssertEqual(distance, 0)
    }

    // MARK: - Coordinate Validation

    func testValidCoordinateAccepted() {
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 37.7749, lon: -122.4194))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: -90, lon: -180))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 90, lon: 180))
        XCTAssertTrue(GeoDistance.isValidCoordinate(lat: 0, lon: 0))
    }

    func testInvalidLatitudeRejected() {
        // The first values outside the inclusive range.
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: 90.0.nextUp, lon: 0))
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: (-90.0).nextDown, lon: 0))
    }

    func testInvalidLongitudeRejected() {
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: 0, lon: 180.0.nextUp))
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: 0, lon: (-180.0).nextDown))
    }

    func testNaNCoordinateRejected() {
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: .nan, lon: 0))
        XCTAssertFalse(GeoDistance.isValidCoordinate(lat: 0, lon: .nan))
    }
}
