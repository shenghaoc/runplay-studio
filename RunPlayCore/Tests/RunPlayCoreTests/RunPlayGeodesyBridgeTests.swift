import XCTest
import RunPlayEngine
import RunPlayEngineTestSupport
@testable import RunPlayCore

/// Parity coverage for the Swift engine geodesy primitives.
///
/// The production Swift `GeoDistance` implementation is the reference oracle.
/// These tests prove the engine kernel reproduces it, including its documented
/// limitations. The class keeps its name so the benchmark script filter in
/// `scripts/run-geodesy-benchmark.sh` still matches.
final class RunPlayGeodesyBridgeTests: XCTestCase {

    // MARK: - Tolerance

    /// Narrow documented tolerance for finite results.
    ///
    /// Absolute 1e-6 m dominates short distances; the relative 1e-12 term
    /// covers intercontinental magnitudes. Both implementations use the same
    /// formula and operation order, so on one platform they agree bit for bit.
    /// This margin exists only so macOS and Linux libm implementations of
    /// `sin`, `cos`, and `atan2` are not required to be bit-identical.
    private static func tolerance(forReference reference: Double) -> Double {
        max(1e-6, abs(reference) * 1e-12)
    }

    /// Compares an engine result against the Swift reference.
    ///
    /// Non-finite results are compared by classification, so a NaN or a signed
    /// infinity must appear on both sides rather than being silently accepted.
    private func assertParity(
        engine engineValue: Double,
        swift swiftReference: Double,
        _ label: @autoclosure () -> String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if swiftReference.isNaN || engineValue.isNaN {
            XCTAssertTrue(
                swiftReference.isNaN && engineValue.isNaN,
                "\(label()): NaN classification diverged "
                    + "(swift=\(swiftReference) engine=\(engineValue))",
                file: file,
                line: line
            )
            return
        }

        if swiftReference.isInfinite || engineValue.isInfinite {
            XCTAssertTrue(
                swiftReference.isInfinite && engineValue.isInfinite
                    && swiftReference.sign == engineValue.sign,
                "\(label()): infinity classification diverged "
                    + "(swift=\(swiftReference) engine=\(engineValue))",
                file: file,
                line: line
            )
            return
        }

        let allowed = Self.tolerance(forReference: swiftReference)
        XCTAssertLessThanOrEqual(
            abs(engineValue - swiftReference),
            allowed,
            "\(label()): swift=\(swiftReference) engine=\(engineValue) tolerance=\(allowed)",
            file: file,
            line: line
        )
    }

    // MARK: - Deterministic fixtures

    private struct Coordinate {
        let latitude: Double
        let longitude: Double
    }

    private struct CoordinatePair {
        let first: Coordinate
        let second: Coordinate
        let label: String
    }

    /// Explicit distance fixtures, including every coordinate pair asserted by
    /// the native C++ tests.
    private static let namedDistancePairs: [CoordinatePair] = [
        .init(
            first: .init(latitude: 37.7749, longitude: -122.4194),
            second: .init(latitude: 37.7749, longitude: -122.4194),
            label: "same point"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: 0),
            label: "origin to origin"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 1, longitude: 0),
            label: "one degree latitude at the equator"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: 1),
            label: "one degree longitude at the equator"
        ),
        .init(
            first: .init(latitude: 1.352083, longitude: 103.819836),
            second: .init(latitude: 1.353083, longitude: 103.820836),
            label: "Singapore short step"
        ),
        .init(
            first: .init(latitude: 37.7749, longitude: -122.4194),
            second: .init(latitude: 34.0522, longitude: -118.2437),
            label: "San Francisco to Los Angeles"
        ),
        .init(
            first: .init(latitude: 34.0522, longitude: -118.2437),
            second: .init(latitude: 37.7749, longitude: -122.4194),
            label: "Los Angeles to San Francisco"
        ),
        .init(
            first: .init(latitude: -33.8688, longitude: 151.2093),
            second: .init(latitude: -37.8136, longitude: 144.9631),
            label: "Sydney to Melbourne"
        ),
        .init(
            first: .init(latitude: 40.7128, longitude: -74.0060),
            second: .init(latitude: 51.5074, longitude: -0.1278),
            label: "New York to London"
        ),
        .init(
            first: .init(latitude: 0, longitude: 179.9995),
            second: .init(latitude: 0, longitude: -179.9995),
            label: "antimeridian crossing"
        ),
        .init(
            first: .init(latitude: -17, longitude: 179.5),
            second: .init(latitude: -17, longitude: -179.5),
            label: "antimeridian crossing at 17S"
        ),
        .init(
            first: .init(latitude: 90, longitude: 0),
            second: .init(latitude: 89, longitude: 0),
            label: "north pole boundary"
        ),
        .init(
            first: .init(latitude: -90, longitude: 0),
            second: .init(latitude: -89, longitude: 0),
            label: "south pole boundary"
        ),
        .init(
            first: .init(latitude: 90, longitude: 45),
            second: .init(latitude: 90, longitude: -135),
            label: "two longitudes at the north pole"
        ),
        .init(
            first: .init(latitude: 90, longitude: 0),
            second: .init(latitude: -90, longitude: 0),
            label: "pole to pole"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: 180),
            label: "equatorial antipodes"
        ),
        .init(
            first: .init(latitude: 45, longitude: 0),
            second: .init(latitude: -45, longitude: 180),
            label: "mid-latitude antipodes"
        ),
        .init(
            first: .init(latitude: 12, longitude: 34),
            second: .init(latitude: -12, longitude: -146),
            label: "antipodes whose haversine term rounds above one"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0.0001, longitude: 180),
            label: "nearly antipodal"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 1e-9, longitude: 180),
            label: "nearly antipodal by 1e-9 degrees"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: 179.999),
            label: "longitude-only near antipodal"
        ),
        .init(
            first: .init(latitude: 1.35, longitude: 103.8),
            second: .init(latitude: 1.350000001, longitude: 103.8),
            label: "1e-9 degree step"
        ),
        .init(
            first: .init(latitude: 1.35, longitude: 103.8),
            second: .init(latitude: 1.3500001, longitude: 103.8),
            label: "1e-7 degree step"
        ),
        .init(
            first: .init(latitude: -0.0, longitude: -0.0),
            second: .init(latitude: 0, longitude: 0),
            label: "signed zero to positive zero"
        ),
        .init(
            first: .init(latitude: 91, longitude: 0),
            second: .init(latitude: 0, longitude: 0),
            label: "invalid first latitude"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: 181),
            label: "invalid second longitude"
        ),
        .init(
            first: .init(latitude: .nan, longitude: 0),
            second: .init(latitude: 0, longitude: 0),
            label: "NaN first latitude"
        ),
        .init(
            first: .init(latitude: 0, longitude: 0),
            second: .init(latitude: 0, longitude: .nan),
            label: "NaN second longitude"
        ),
        .init(
            first: .init(latitude: .infinity, longitude: 0),
            second: .init(latitude: 0, longitude: 0),
            label: "infinite first latitude"
        ),
        .init(
            first: .init(latitude: 0, longitude: -.infinity),
            second: .init(latitude: 0, longitude: 0),
            label: "negative infinite first longitude"
        ),
    ]

    // MARK: - Distance parity

    /// Parity over the labelled rows of `namedDistancePairs`: identical points,
    /// each formula term, city pairs in both directions, the antimeridian, the
    /// poles, antipodes and the antipodal NaN limitation, tiny steps, signed
    /// zero, and an invalid first or second coordinate.
    func testDistanceMatchesSwiftAcrossDeterministicFixtures() {
        for fixture in Self.namedDistancePairs {
            let swiftReference = GeoDistance.distanceMeters(
                fromLat: fixture.first.latitude,
                lon: fixture.first.longitude,
                toLat: fixture.second.latitude,
                lon: fixture.second.longitude
            )
            let engineValue = EngineGeodesy.distanceMeters(
                latitude1: fixture.first.latitude,
                longitude1: fixture.first.longitude,
                latitude2: fixture.second.latitude,
                longitude2: fixture.second.longitude
            )
            assertParity(engine: engineValue, swift: swiftReference, fixture.label)
        }
    }

    // MARK: - Projection parity

    /// The projection has no decision: the centre sets the two scale factors
    /// and the offset multiplies them. Each row is one class of centre or of
    /// offset; the last two show that a non-finite operand propagates.
    func testProjectionMatchesSwiftAcrossDeterministicFixtures() {
        let singapore = Coordinate(latitude: 1.352083, longitude: 103.819836)
        let rows: [(label: String, point: Coordinate, center: Coordinate)] = [
            ("the centre itself", singapore, singapore),
            (
                "equatorial centre, route-scale offsets",
                .init(latitude: 0.001, longitude: -0.001),
                .init(latitude: 0, longitude: 0)
            ),
            (
                "signed-zero centre and point",
                .init(latitude: -0.0, longitude: 0),
                .init(latitude: -0.0, longitude: -0.0)
            ),
            (
                "Singapore-scale centre, 1e-9 degree offsets",
                .init(latitude: singapore.latitude + 1e-9, longitude: singapore.longitude - 1e-9),
                singapore
            ),
            (
                "southern-hemisphere centre",
                .init(latitude: -33.8788, longitude: 151.3093),
                .init(latitude: -33.8688, longitude: 151.2093)
            ),
            (
                "high-latitude centre",
                .init(latitude: 72, longitude: 24),
                .init(latitude: 71, longitude: 25)
            ),
            (
                "pole centre",
                .init(latitude: 85, longitude: 195),
                .init(latitude: 90, longitude: 180)
            ),
            (
                "antimeridian-adjacent centre, point across it",
                .init(latitude: 0, longitude: 180.4999),
                .init(latitude: 0, longitude: 179.9999)
            ),
            (
                "continental-scale offsets",
                .init(latitude: 90, longitude: -30),
                .init(latitude: 45, longitude: 90)
            ),
            (
                "non-finite point: NaN latitude",
                .init(latitude: .nan, longitude: 0),
                .init(latitude: 0, longitude: 0)
            ),
            (
                "non-finite centre: infinite centre longitude",
                .init(latitude: 0, longitude: 0),
                .init(latitude: 0, longitude: .infinity)
            ),
        ]

        for (label, point, center) in rows {
            let swiftReference = GeoDistance.latLonToMeters(
                lat: point.latitude,
                lon: point.longitude,
                centerLat: center.latitude,
                centerLon: center.longitude
            )
            let engineValue = EngineGeodesy.projectToLocalMeters(
                latitude: point.latitude,
                longitude: point.longitude,
                centerLatitude: center.latitude,
                centerLongitude: center.longitude
            )
            assertParity(engine: engineValue.xMeters, swift: swiftReference.x, "\(label) x")
            assertParity(engine: engineValue.zMeters, swift: swiftReference.z, "\(label) z")
        }

        // Boundary: Core projects the centre to exactly zero. The engine's own
        // test (`run_projection_tests`) asserts the same for the kernel.
        let centre = GeoDistance.latLonToMeters(
            lat: singapore.latitude,
            lon: singapore.longitude,
            centerLat: singapore.latitude,
            centerLon: singapore.longitude
        )
        XCTAssertEqual(centre.x, 0)
        XCTAssertEqual(centre.z, 0)
    }
}

/// Kernel inputs for the benchmark below: a reproducible seeded corpus.
extension RunPlayGeodesyBridgeTests {
    private typealias GeodesyPair = (Double, Double, Double, Double)
    private typealias GeodesyWords = (UInt64, UInt64, UInt64, UInt64)

    private static func words(_ pair: GeodesyPair) -> GeodesyWords {
        let (lat, lon, centerLat, centerLon) = pair
        let valid = EngineGeodesy.isValidCoordinate(latitude: lat, longitude: lon)
        let distance = EngineGeodesy.distanceMeters(
            latitude1: lat, longitude1: lon, latitude2: centerLat, longitude2: centerLon
        )
        let projection = EngineGeodesy.projectToLocalMeters(
            latitude: lat, longitude: lon, centerLatitude: centerLat, centerLongitude: centerLon
        )
        return (valid ? 1 : 0, distance.bitPattern, projection.xMeters.bitPattern, projection.zMeters.bitPattern)
    }

    private static func seededPair(_ random: inout SplitMix64) -> GeodesyPair {
        func unit() -> Double { Double(random.next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
        return (unit() * 180.0 - 90.0, unit() * 360.0 - 180.0,
                unit() * 180.0 - 90.0, unit() * 360.0 - 180.0)
    }
}

extension RunPlayGeodesyBridgeTests {
    func testSwiftEngineGeodesyKernelBenchmark() throws {
        guard ProcessInfo.processInfo.environment["RUNPLAY_BENCHMARK"] == "1" else {
            throw XCTSkip("Set RUNPLAY_BENCHMARK=1 via scripts/run-geodesy-benchmark.sh to measure the release kernels")
        }

        let includeProductLimit = ProcessInfo.processInfo.environment["RUNPLAY_BENCHMARK_PRODUCT_LIMIT"] == "1"
        let sizes = includeProductLimit ? [100_000, WorkoutImportResourceLimits.maxRoutePointCount] : [100_000]
        let clock = ContinuousClock()
        for size in sizes {
            var random = SplitMix64(seed: 0xae15_57f3_6c0f_12b8)
            let pairs = (0..<size).map { _ in Self.seededPair(&random) }
            func timed() -> (Double, UInt64) {
                var sink: UInt64 = 0
                let duration = clock.measure {
                    for pair in pairs {
                        let words = Self.words(pair)
                        sink &+= words.0 &+ words.1 &+ words.2 &+ words.3
                    }
                }
                let parts = duration.components
                return (Double(parts.seconds) * 1_000 + Double(parts.attoseconds) * 1e-15, sink)
            }
            let reference = timed().1
            XCTAssertEqual(timed().1, reference)
            var swiftTimes: [Double] = []
            for _ in 0..<9 {
                let run = timed()
                XCTAssertEqual(run.1, reference)
                swiftTimes.append(run.0)
            }
            let swiftMedian = swiftTimes.sorted()[4]
            print("Geodesy kernel-level: pairs=\(size) Swift=\(swiftMedian)ms")
        }
    }
}
