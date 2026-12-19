import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// `ComparisonRouteProjectionService` and `ComparisonRouteScene`. The demo
/// pair is the committed files `RunPlayStudio/Resources/sample_run.json` and
/// `RunPlayStudio/Resources/fixtures/comparison_park_run.json`, read by path.
final class ComparisonRouteProjectionServiceTests: XCTestCase {

    let service = ComparisonRouteProjectionService()

    // MARK: - Basic Projection

    func testSharedProjectionReturnsFiniteCoordinates() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 20)
        let comparison = createRoute(startLat: 37.7750, startLon: -122.4195, count: 20)

        let result = service.project(primary: primary, comparison: comparison)

        for point in result.primaryRoute {
            XCTAssertTrue(point.xMeters.isFinite, "Primary x should be finite")
            XCTAssertTrue(point.yMeters.isFinite, "Primary y should be finite")
            XCTAssertTrue(point.zMeters.isFinite, "Primary z should be finite")
            XCTAssertFalse(point.xMeters.isNaN, "Primary x should not be NaN")
            XCTAssertFalse(point.yMeters.isNaN, "Primary y should not be NaN")
            XCTAssertFalse(point.zMeters.isNaN, "Primary z should not be NaN")
        }

        for point in result.comparisonRoute {
            XCTAssertTrue(point.xMeters.isFinite, "Comparison x should be finite")
            XCTAssertTrue(point.yMeters.isFinite, "Comparison y should be finite")
            XCTAssertTrue(point.zMeters.isFinite, "Comparison z should be finite")
            XCTAssertFalse(point.xMeters.isNaN, "Comparison x should not be NaN")
            XCTAssertFalse(point.yMeters.isNaN, "Comparison y should not be NaN")
            XCTAssertFalse(point.zMeters.isNaN, "Comparison z should not be NaN")
        }
    }

    func testPrimaryAndComparisonUseSameOrigin() {
        // Both routes start at the same location — their first points should
        // project to the same coordinates since they share the same origin.
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 10)
        let comparison = createRoute(startLat: 37.7749, startLon: -122.4194, count: 10)

        let result = service.project(primary: primary, comparison: comparison)

        // First points of each route at same lat/lon should be at the same x/z
        XCTAssertEqual(result.primaryRoute[0].xMeters, result.comparisonRoute[0].xMeters, accuracy: 0.01,
                       "Same-location points should share x coordinate")
        XCTAssertEqual(result.primaryRoute[0].zMeters, result.comparisonRoute[0].zMeters, accuracy: 0.01,
                       "Same-location points should share z coordinate")
    }

    func testCombinedBoundsIncludeBothRoutes() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 20)
        let comparison = createRoute(startLat: 37.7800, startLon: -122.4200, count: 20)

        let result = service.project(primary: primary, comparison: comparison)

        // Combined bounds should encompass all points
        for point in result.primaryRoute {
            XCTAssertGreaterThanOrEqual(point.xMeters, result.combinedBounds.min.x - 0.01)
            XCTAssertLessThanOrEqual(point.xMeters, result.combinedBounds.max.x + 0.01)
            XCTAssertGreaterThanOrEqual(point.zMeters, result.combinedBounds.min.z - 0.01)
            XCTAssertLessThanOrEqual(point.zMeters, result.combinedBounds.max.z + 0.01)
        }

        for point in result.comparisonRoute {
            XCTAssertGreaterThanOrEqual(point.xMeters, result.combinedBounds.min.x - 0.01)
            XCTAssertLessThanOrEqual(point.xMeters, result.combinedBounds.max.x + 0.01)
            XCTAssertGreaterThanOrEqual(point.zMeters, result.combinedBounds.min.z - 0.01)
            XCTAssertLessThanOrEqual(point.zMeters, result.combinedBounds.max.z + 0.01)
        }
    }

    // MARK: - Different Route Lengths

    func testDifferentRouteLengthsDoNotCrash() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 100)
        let comparison = createRoute(startLat: 37.7750, startLon: -122.4195, count: 10)

        let result = service.project(primary: primary, comparison: comparison)

        XCTAssertEqual(result.primaryRoute.count, 100)
        XCTAssertEqual(result.comparisonRoute.count, 10)
        XCTAssertTrue(result.hasValidRoutes)
    }

    // MARK: - Empty/Invalid Routes

    func testEmptyPrimaryReturnsWarning() {
        let comparison = createRoute(startLat: 37.7750, startLon: -122.4195, count: 10)

        let result = service.project(primary: [], comparison: comparison)

        XCTAssertTrue(result.primaryRoute.isEmpty)
        XCTAssertTrue(result.warnings.contains(.tooFewPoints))
        XCTAssertFalse(result.hasPrimaryRoute)
        XCTAssertFalse(result.hasValidRoutes)
    }

    func testEmptyComparisonReturnsWarning() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 10)

        let result = service.project(primary: primary, comparison: [])

        XCTAssertTrue(result.comparisonRoute.isEmpty)
        XCTAssertTrue(result.warnings.contains(.tooFewPoints))
        XCTAssertTrue(result.hasPrimaryRoute)
        XCTAssertFalse(result.hasComparisonRoute)
    }

    func testSinglePointRouteProjects() {
        let primary = [createPoint(lat: 37.7749, lon: -122.4194, alt: 10)]
        let comparison = createRoute(startLat: 37.7750, startLon: -122.4195, count: 10)

        let result = service.project(primary: primary, comparison: comparison)

        XCTAssertEqual(result.primaryRoute.count, 1)
        XCTAssertFalse(result.hasPrimaryRoute) // Need >= 2 for polyline
        XCTAssertTrue(result.hasComparisonRoute)
    }

    // MARK: - Elevation Exaggeration

    func testElevationExaggerationAppliesConsistently() {
        var svc = ComparisonRouteProjectionService()
        svc.elevationExaggeration = 3.0

        let primary = [
            createPoint(lat: 37.7749, lon: -122.4194, alt: 10),
            createPoint(lat: 37.7750, lon: -122.4193, alt: 30)
        ]
        let comparison = [
            createPoint(lat: 37.7751, lon: -122.4195, alt: 10),
            createPoint(lat: 37.7752, lon: -122.4194, alt: 50)
        ]

        let result = svc.project(primary: primary, comparison: comparison)

        // Primary: 20m elevation diff * 3x = 60m
        let primaryDiff = result.primaryRoute[1].yMeters - result.primaryRoute[0].yMeters
        XCTAssertEqual(primaryDiff, 60, accuracy: 1)

        // Comparison: 40m elevation diff * 3x = 120m
        let compDiff = result.comparisonRoute[1].yMeters - result.comparisonRoute[0].yMeters
        XCTAssertEqual(compDiff, 120, accuracy: 1)
    }

    func testCorrectedProfilesShareBaselineAndPreserveRouteAlignment() {
        let primary = createProfileRoute(
            startLat: 37.7749,
            altitudes: [10, 1_000, 12],
            routeSegmentIndex: 2
        )
        let comparison = createProfileRoute(
            startLat: 37.7752,
            altitudes: [20, 21, 22],
            routeSegmentIndex: 7
        )
        let primaryProfile = ElevationProfile(routePoints: primary)
        let comparisonProfile = ElevationProfile(routePoints: comparison)

        XCTAssertTrue(primaryProfile.sourceAltitudeWasRejected(atPointIndex: 1))

        let result = service.project(
            primary: primary,
            comparison: comparison,
            primaryElevationProfile: primaryProfile,
            comparisonElevationProfile: comparisonProfile
        )

        XCTAssertEqual(result.primaryRoute.map(\.sourceIndex), [0, 1, 2])
        XCTAssertEqual(result.primaryRoute.map(\.distanceFromStartMeters), [0, 50, 100])
        XCTAssertEqual(result.primaryRoute.map(\.routeSegmentIndex), [2, 2, 2])
        XCTAssertEqual(result.primaryRoute[0].yMeters, 0, accuracy: 0.001)
        XCTAssertEqual(result.primaryRoute[1].yMeters, 2, accuracy: 0.001)
        XCTAssertEqual(result.primaryRoute[2].yMeters, 4, accuracy: 0.001)

        XCTAssertEqual(result.comparisonRoute.map(\.sourceIndex), [0, 1, 2])
        XCTAssertEqual(result.comparisonRoute.map(\.distanceFromStartMeters), [0, 50, 100])
        XCTAssertEqual(result.comparisonRoute.map(\.routeSegmentIndex), [7, 7, 7])
        XCTAssertEqual(result.comparisonRoute[0].yMeters, 20, accuracy: 0.001)
        XCTAssertEqual(result.comparisonRoute[1].yMeters, 22, accuracy: 0.001)
        XCTAssertEqual(result.comparisonRoute[2].yMeters, 24, accuracy: 0.001)
    }

    func testComparisonFlattensOnlyRouteWithoutMeaningfulElevation() {
        let primary = createProfileRoute(startLat: 37.7749, altitudes: [10, 100])
        let comparison = createProfileRoute(startLat: 37.7752, altitudes: [20, 40])
        let strictPolicy = RouteQualityPolicy(minimumReliableAltitudeSampleCount: 3)
        let primaryProfile = ElevationProfile(routePoints: primary, policy: strictPolicy)
        let comparisonProfile = ElevationProfile(routePoints: comparison)

        XCTAssertFalse(primaryProfile.hasMeaningfulElevation)
        XCTAssertTrue(comparisonProfile.hasMeaningfulElevation)

        let result = service.project(
            primary: primary,
            comparison: comparison,
            primaryElevationProfile: primaryProfile,
            comparisonElevationProfile: comparisonProfile
        )

        XCTAssertEqual(result.primaryRoute.map(\.yMeters), [0, 0])
        XCTAssertEqual(result.comparisonRoute[0].yMeters, 0, accuracy: 0.001)
        XCTAssertEqual(result.comparisonRoute[1].yMeters, 40, accuracy: 0.001)
    }

    // MARK: - Warnings Passthrough

    func testExistingWarningsPassthrough() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 10)
        let comparison = createRoute(startLat: 37.7750, startLon: -122.4195, count: 10)

        let result = service.project(
            primary: primary,
            comparison: comparison,
            existingWarnings: [.differentDistances, .differentRouteShape]
        )

        XCTAssertTrue(result.warnings.contains(.differentDistances))
        XCTAssertTrue(result.warnings.contains(.differentRouteShape))
    }

    // MARK: - NaN/Invalid Coordinates

    func testComparisonKeepsSourceIndexAfterCoordinateFilteringWithProfiles() {
        var primary = createProfileRoute(
            startLat: 37.7749,
            altitudes: [10, 15, 20],
            routeSegmentIndex: 4
        )
        var comparison = createProfileRoute(
            startLat: 37.7752,
            altitudes: [12, 18, 22],
            routeSegmentIndex: 7
        )
        primary[1].latitude = .nan
        comparison[1].longitude = .infinity

        let primaryProfile = ElevationProfile(routePoints: primary)
        let comparisonProfile = ElevationProfile(routePoints: comparison)

        let result = service.project(
            primary: primary,
            comparison: comparison,
            primaryElevationProfile: primaryProfile,
            comparisonElevationProfile: comparisonProfile
        )

        // Original indices must be preserved so elevation samples attach correctly.
        XCTAssertEqual(result.primaryRoute.map(\.sourceIndex), [0, 2])
        XCTAssertEqual(result.primaryRoute.map(\.distanceFromStartMeters), [0, 100])
        XCTAssertEqual(result.primaryRoute.map(\.routeSegmentIndex), [4, 4])
        // Shared baseline min corrected alt = 10; exaggeration default 2.0.
        XCTAssertEqual(result.primaryRoute[0].yMeters, 0, accuracy: 0.001)
        XCTAssertEqual(result.primaryRoute[1].yMeters, 20, accuracy: 0.001)

        XCTAssertEqual(result.comparisonRoute.map(\.sourceIndex), [0, 2])
        XCTAssertEqual(result.comparisonRoute.map(\.distanceFromStartMeters), [0, 100])
        XCTAssertEqual(result.comparisonRoute.map(\.routeSegmentIndex), [7, 7])
        XCTAssertEqual(result.comparisonRoute[0].yMeters, 4, accuracy: 0.001)
        XCTAssertEqual(result.comparisonRoute[1].yMeters, 24, accuracy: 0.001)
    }

    // MARK: - Missing Elevation

    func testMissingElevationHandled() {
        let primary = [
            createPoint(lat: 37.7749, lon: -122.4194, alt: nil),
            createPoint(lat: 37.7750, lon: -122.4193, alt: nil)
        ]
        let comparison = [
            createPoint(lat: 37.7751, lon: -122.4195, alt: nil),
            createPoint(lat: 37.7752, lon: -122.4194, alt: nil)
        ]

        let result = service.project(primary: primary, comparison: comparison)

        // All y values should be 0 (no elevation data)
        for point in result.primaryRoute + result.comparisonRoute {
            XCTAssertEqual(point.yMeters, 0, accuracy: 0.01)
        }
    }

    // MARK: - ComparisonRouteScene Model

    func testMaxExtentIsFinite() {
        let primary = createRoute(startLat: 37.7749, startLon: -122.4194, count: 20)
        let comparison = createRoute(startLat: 37.7800, startLon: -122.4200, count: 15)

        let result = service.project(primary: primary, comparison: comparison)

        XCTAssertTrue(result.maxExtent.isFinite)
        XCTAssertGreaterThan(result.maxExtent, 0)
        XCTAssertTrue(result.center.x.isFinite)
        XCTAssertTrue(result.center.y.isFinite)
        XCTAssertTrue(result.center.z.isFinite)
    }

    // MARK: - Demo Fixtures

    func testDemoComparisonFixturesProduceScene() throws {
        let primary = try loadFixture("sample_run.json")
        let comparison = try loadFixture("fixtures/comparison_park_run.json")

        let result = service.project(primary: primary.routePoints, comparison: comparison.routePoints)

        XCTAssertTrue(result.hasPrimaryRoute)
        XCTAssertTrue(result.hasComparisonRoute)
        XCTAssertTrue(result.hasValidRoutes)
        XCTAssertTrue(result.maxExtent.isFinite)
        XCTAssertTrue(result.center.x.isFinite)

        // All projected points should be finite
        for point in result.primaryRoute + result.comparisonRoute {
            XCTAssertTrue(point.xMeters.isFinite)
            XCTAssertTrue(point.yMeters.isFinite)
            XCTAssertTrue(point.zMeters.isFinite)
        }
    }

    // MARK: - Helpers

    private func createRoute(startLat: Double, startLon: Double, count: Int) -> [RoutePoint] {
        (0..<count).map { i in
            let fraction = Double(i) / Double(max(count - 1, 1))
            return RoutePoint(
                timestamp: Date().addingTimeInterval(Double(i) * 5),
                latitude: startLat + fraction * 0.01,
                longitude: startLon + fraction * 0.005,
                altitudeMeters: 10 + fraction * 30,
                distanceFromStartMeters: fraction * 5000,
                elapsedSeconds: fraction * 1500,
                heartRateBPM: 120 + fraction * 40
            )
        }
    }

    private func createPoint(lat: Double, lon: Double, alt: Double?) -> RoutePoint {
        RoutePoint(
            timestamp: Date(),
            latitude: lat,
            longitude: lon,
            altitudeMeters: alt,
            distanceFromStartMeters: 0,
            elapsedSeconds: 0
        )
    }

    private func createProfileRoute(
        startLat: Double,
        altitudes: [Double?],
        routeSegmentIndex: Int = 0
    ) -> [RoutePoint] {
        altitudes.enumerated().map { index, altitude in
            RoutePoint(
                timestamp: Date().addingTimeInterval(Double(index) * 15),
                latitude: startLat + Double(index) * 0.0001,
                longitude: -122.4194,
                altitudeMeters: altitude,
                distanceFromStartMeters: Double(index) * 50,
                elapsedSeconds: Double(index) * 15,
                routeSegmentIndex: routeSegmentIndex
            )
        }
    }

    private func loadFixture(_ path: String) throws -> RunWorkout {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayPlatformTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayPlatform
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent(path)
        return try JSONWorkoutImporter().importWorkout(from: url)
    }
}
