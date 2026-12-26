import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

extension GeoDistance {
    /// The relative tolerance for a test that compares a distance an earlier
    /// call can change.
    ///
    /// `CLLocation.distance(from:)` reuses a scale from the previous call when
    /// that call was at nearly the same latitude, so one pair can give two
    /// values. Tests run in parallel, so the previous call can come from
    /// another test. The largest measured difference is 8.8e-5 of the
    /// distance, on a one-degree step. A sphere is off by 1.1e-3 or more in
    /// the degree lengths of `GeoDistanceTests`, so this tolerance still tells
    /// the ellipsoid from a sphere.
    static let previousCallRelativeTolerance = 1e-4

    /// Whether `actual` is within `previousCallRelativeTolerance` of `reference`.
    static func isWithinPreviousCallTolerance(_ actual: Double, of reference: Double) -> Bool {
        abs(actual - reference) <= abs(reference) * previousCallRelativeTolerance
    }
}

@Suite struct GeoDistanceTests {

    // MARK: - Known Distance Tests

    @Test func testDistanceBetweenSamePointIsZero() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 37.7749, lon: -122.4194,
            toLat: 37.7749, lon: -122.4194
        )
        #expect(abs(distance - 0) <= 0.001)
    }

    /// Distances are on the WGS-84 ellipsoid, not a sphere: a degree of
    /// latitude is shorter at the equator than near a pole, and a degree of
    /// longitude at the equator is longer than either. Each reference is the
    /// published WGS-84 geodesic length.
    @Test func testDegreeLengthsFollowTheEllipsoid() {
        let equatorLatitude = GeoDistance.distanceMeters(fromLat: 0, lon: 0, toLat: 1, lon: 0)
        let polarLatitude = GeoDistance.distanceMeters(fromLat: 89, lon: 0, toLat: 90, lon: 0)
        let equatorLongitude = GeoDistance.distanceMeters(fromLat: 0, lon: 0, toLat: 0, lon: 1)
        #expect(GeoDistance.isWithinPreviousCallTolerance(equatorLatitude, of: 110_574.4))
        #expect(GeoDistance.isWithinPreviousCallTolerance(polarLatitude, of: 111_693.9))
        #expect(GeoDistance.isWithinPreviousCallTolerance(equatorLongitude, of: 111_319.5))
    }

    /// A call at latitude 1 leaves a scale that the next call reuses for the
    /// degree of latitude that ends there. The result moves by about 0.25 m
    /// and stays within the tolerance.
    @Test func testDegreeLengthAfterACallAtTheSameLatitudeStaysWithinTolerance() {
        _ = GeoDistance.distanceMeters(fromLat: 1, lon: 10, toLat: 1, lon: 11)
        let equatorLatitude = GeoDistance.distanceMeters(fromLat: 0, lon: 0, toLat: 1, lon: 0)
        #expect(GeoDistance.isWithinPreviousCallTolerance(equatorLatitude, of: 110_574.4))
    }

    @Test func testDistanceIsSymmetricAndCrossesTheAntimeridian() {
        let forward = GeoDistance.distanceMeters(fromLat: 37.7749, lon: -122.4194, toLat: 34.0522, lon: -118.2437)
        let reverse = GeoDistance.distanceMeters(fromLat: 34.0522, lon: -118.2437, toLat: 37.7749, lon: -122.4194)
        // Core Location's two directions can differ in the last bit. An
        // earlier call does not change a distance this long, so both limits
        // stay absolute.
        #expect(abs(forward - reverse) <= 1e-6)
        // San Francisco to Los Angeles on the WGS-84 ellipsoid.
        #expect(abs(forward - 559_042) <= 1)
        // 0.001 degree of longitude across the antimeridian, not 359.999 degrees.
        let across = GeoDistance.distanceMeters(fromLat: 0, lon: 179.9995, toLat: 0, lon: -179.9995)
        #expect(GeoDistance.isWithinPreviousCallTolerance(across, of: 111.3195))
    }

    @Test func testTinySeparationStaysPositive() {
        let distance = GeoDistance.distanceMeters(
            fromLat: 37.7749, lon: -122.4194, toLat: 37.7749 + 1e-9, lon: -122.4194
        )
        #expect(distance > 0)
        #expect(distance < 0.001)
    }

    /// Core Location can return a wrong distance when calls at different
    /// latitudes run at the same time. Serialized, every result matches the
    /// single-threaded value within the tolerance for the previous call.
    @Test func testConcurrentDistancesMatchSingleThreadedValues() {
        struct CoordinatePair: Sendable {
            let fromLat: Double, fromLon: Double, toLat: Double, toLon: Double
        }
        var pairs: [CoordinatePair] = [
            CoordinatePair(fromLat: -64, fromLon: 10, toLat: -64, toLon: 11)
        ]
        for latitude in stride(from: -80.0, through: 80.0, by: 16.0) {
            pairs.append(CoordinatePair(fromLat: latitude, fromLon: 10, toLat: latitude, toLon: 11))
            pairs.append(CoordinatePair(fromLat: latitude, fromLon: 10, toLat: latitude + 1, toLon: 10))
        }
        let expected = pairs.map {
            GeoDistance.distanceMeters(fromLat: $0.fromLat, lon: $0.fromLon, toLat: $0.toLat, lon: $0.toLon)
        }
        let worstError = Mutex(0.0)
        DispatchQueue.concurrentPerform(iterations: 200_000) { iteration in
            let index = iteration % pairs.count
            let pair = pairs[index]
            let actual = GeoDistance.distanceMeters(
                fromLat: pair.fromLat, lon: pair.fromLon, toLat: pair.toLat, lon: pair.toLon
            )
            let error = actual.isFinite ? abs(actual - expected[index]) / expected[index] : Double.infinity
            if error > GeoDistance.previousCallRelativeTolerance {
                worstError.withLock { $0 = max($0, error) }
            }
        }
        let worst = worstError.withLock { $0 }
        #expect(worst <= GeoDistance.previousCallRelativeTolerance, "largest relative error \(worst)")
    }

    // MARK: - Coordinate Validation

    @Test func testValidCoordinateAccepted() {
        #expect(GeoDistance.isValidCoordinate(lat: 37.7749, lon: -122.4194))
        #expect(GeoDistance.isValidCoordinate(lat: -90, lon: -180))
        #expect(GeoDistance.isValidCoordinate(lat: 90, lon: 180))
        #expect(GeoDistance.isValidCoordinate(lat: 0, lon: 0))
    }
}

@Suite struct GeoDistanceCaseTests {
    /// One case: its name and the coordinate pairs it checks.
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
