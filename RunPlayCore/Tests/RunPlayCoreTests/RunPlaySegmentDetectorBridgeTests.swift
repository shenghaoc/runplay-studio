import XCTest
@testable import RunPlayCore
import RunPlayEngineTestSupport

/// Behaviour coverage for the segment-detection bridge candidate selection.
/// The golden digest in `SegmentDetectionGoldenTests` pins the full output
/// across the generated fixture matrix.
final class RunPlaySegmentDetectorBridgeTests: XCTestCase {

    // MARK: - Named fixtures

    func testPauseSpanningUsesActiveTime() throws {
        let points = TestFixtures.makePauseSpanningRoute()
        _ = RunWorkout(routePoints: points)
        let timeline = WorkoutTimeline(routePoints: points)
        let elevationProfile = ElevationProfile(routePoints: points)
        let config = Self.makeDefaultConfig(
            points: points,
            timeline: timeline,
            elevationProfile: elevationProfile
        )

        let bridgeResult = try RunPlaySegmentDetectorBridge.search(
            routePoints: points, timeline: timeline,
            elevationProfile: elevationProfile, configuration: config,
            cancellationCheckStride: 2048, isCancelled: { false }
        )

        // Must have fastest 1km
        let bridge1km = bridgeResult.candidates.first { $0.kind == .fastest1km }
        XCTAssertNotNil(bridge1km, "Bridge should find fastest 1km")

        // Every candidate, with the values the production path gives. They
        // replace the comparison with the retired Swift detector, using its
        // tolerance.
        let expected: [(RunPlaySegmentWindowKind, start: Double, end: Double, selection: Double)] = [
            (.fastest400m, 0, 400, 300),
            (.fastest1km, 0, 1_000, 300),
            (.slowest1km, 1_000, 2_000, 600),
            (.fastestOneMile, 0, 1_609.344, 413.58864232879984),
        ]
        XCTAssertEqual(bridgeResult.candidates.map(\.kind), expected.map(\.0))
        for (candidate, want) in zip(bridgeResult.candidates, expected) {
            let label = "\(candidate.kind)"
            assertClose(candidate.startDistanceMeters, want.start, message: "\(label) start")
            assertClose(candidate.endDistanceMeters, want.end, message: "\(label) end")
            assertClose(candidate.selectionValue, want.selection, message: "\(label) selection")
        }
    }

    func testElevationRoute() throws {
        let points = TestFixtures.makeClimbingRoute()
        let timeline = WorkoutTimeline(routePoints: points)
        let elevationProfile = ElevationProfile(routePoints: points)

        let config = SegmentDetectorSearchConfiguration(
            fastest400mDistanceMeters: 400, fastest400mStepMeters: 50,
            oneKilometerDistanceMeters: 1000, oneKilometerStepMeters: 50,
            minimumValidPaceSecondsPerKilometer: 120,
            maximumValidPaceSecondsPerKilometer: 1200,
            elevationEnabled: elevationProfile.hasMeaningfulElevation,
            elevationWindowDistanceMeters: 500,
            elevationStepMeters: 100,
            maximumEvaluationsPerSearch: 10000
        )

        let bridgeResult = try RunPlaySegmentDetectorBridge.search(
            routePoints: points, timeline: timeline,
            elevationProfile: elevationProfile, configuration: config,
            cancellationCheckStride: 2048, isCancelled: { false }
        )

        let climb = bridgeResult.candidates.first { $0.kind == .biggestClimb }
        XCTAssertNotNil(climb, "Should find biggest climb")
    }

    func testNoElevationWhenDisabled() throws {
        let points = TestFixtures.makeClimbingRoute()
        let timeline = WorkoutTimeline(routePoints: points)
        let elevationProfile = ElevationProfile(routePoints: points)

        let config = SegmentDetectorSearchConfiguration(
            fastest400mDistanceMeters: 400, fastest400mStepMeters: 50,
            oneKilometerDistanceMeters: 1000, oneKilometerStepMeters: 50,
            minimumValidPaceSecondsPerKilometer: 120,
            maximumValidPaceSecondsPerKilometer: 1200,
            elevationEnabled: false,
            elevationWindowDistanceMeters: 0,
            elevationStepMeters: 0,
            maximumEvaluationsPerSearch: 10000
        )

        let bridgeResult = try RunPlaySegmentDetectorBridge.search(
            routePoints: points, timeline: timeline,
            elevationProfile: elevationProfile, configuration: config,
            cancellationCheckStride: 2048, isCancelled: { false }
        )

        let climb = bridgeResult.candidates.first { $0.kind == .biggestClimb }
        XCTAssertNil(climb, "No climb when elevation disabled")
        let descent = bridgeResult.candidates.first { $0.kind == .biggestDescent }
        XCTAssertNil(descent, "No descent when elevation disabled")
    }

    func testSeparatedReliableElevationRunsRemainValid() throws {
        let points = TestFixtures.makeSeparatedElevationRunsRoute()
        let timeline = WorkoutTimeline(routePoints: points)
        let elevationProfile = ElevationProfile(routePoints: points)
        XCTAssertTrue(elevationProfile.hasMeaningfulElevation)

        let config = SegmentDetectorSearchConfiguration(
            fastest400mDistanceMeters: 400, fastest400mStepMeters: 50,
            oneKilometerDistanceMeters: 1_000, oneKilometerStepMeters: 50,
            minimumValidPaceSecondsPerKilometer: 120,
            maximumValidPaceSecondsPerKilometer: 1_200,
            elevationEnabled: true,
            elevationWindowDistanceMeters: 200,
            elevationStepMeters: 100,
            maximumEvaluationsPerSearch: 1_000
        )

        // Missing-altitude gaps must separate, not invalidate, reliable runs.
        let result = try RunPlaySegmentDetectorBridge.search(
            routePoints: points,
            timeline: timeline,
            elevationProfile: elevationProfile,
            configuration: config,
            cancellationCheckStride: 2_048,
            isCancelled: { false }
        )
        XCTAssertTrue(
            result.candidates.contains { $0.kind == .biggestClimb || $0.kind == .biggestDescent },
            "Missing-altitude gaps must separate, not invalidate, reliable runs"
        )
    }

    func testCancellationPropagatesDuringInputConversion() {
        let points = TestFixtures.makeBudgetRoute()
        let timeline = WorkoutTimeline(routePoints: points)
        let elevationProfile = ElevationProfile(routePoints: points)
        let config = Self.makeDefaultConfig(
            points: points,
            timeline: timeline,
            elevationProfile: elevationProfile
        )

        XCTAssertThrowsError(try RunPlaySegmentDetectorBridge.search(
            routePoints: points,
            timeline: timeline,
            elevationProfile: elevationProfile,
            configuration: config,
            cancellationCheckStride: 1,
            isCancelled: { true }
        )) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    // MARK: - Degenerate routes

    func testBridgeHandlesEmptyRoute() throws {
        let result = try RunPlaySegmentDetectorBridge.search(
            routePoints: [], timeline: WorkoutTimeline(routePoints: []),
            elevationProfile: ElevationProfile(routePoints: []),
            configuration: Self.makeDefaultConfig(
                points: [],
                timeline: WorkoutTimeline(routePoints: []),
                elevationProfile: ElevationProfile(routePoints: [])
            ),
            cancellationCheckStride: 1, isCancelled: { false }
        )
        XCTAssertEqual(result.candidates.count, 0)
    }

    func testBridgeHandlesSinglePoint() throws {
        let point = RoutePoint(timestamp: Date(), latitude: 0, longitude: 0,
                               altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0)
        let points = [point]
        let result = try RunPlaySegmentDetectorBridge.search(
            routePoints: points,
            timeline: WorkoutTimeline(routePoints: points),
            elevationProfile: ElevationProfile(routePoints: points),
            configuration: Self.makeDefaultConfig(
                points: points,
                timeline: WorkoutTimeline(routePoints: points),
                elevationProfile: ElevationProfile(routePoints: points)
            ),
            cancellationCheckStride: 1, isCancelled: { false }
        )
        XCTAssertEqual(result.candidates.count, 0)
    }

    // MARK: - Helpers

    static func makeDefaultConfig(
        points: [RoutePoint],
        timeline: WorkoutTimeline,
        elevationProfile: ElevationProfile
    ) -> SegmentDetectorSearchConfiguration {
        let distanceSpan = timeline.totalDistanceMeters - timeline.startDistanceMeters
        let routeCount = points.count
        let bounded400Step = RouteAnalysisBudget.boundedStep(
            preferredStep: 50, distanceSpan: distanceSpan,
            routePointCount: routeCount
        )
        let bounded1kmStep = RouteAnalysisBudget.boundedStep(
            preferredStep: 50, distanceSpan: distanceSpan,
            routePointCount: routeCount
        )
        let boundedRecordStep = RouteAnalysisBudget.boundedStep(
            preferredStep: 50, distanceSpan: distanceSpan,
            routePointCount: routeCount
        )
        let policy = RouteQualityPolicy.runningDefault
        let elevationEnabled = elevationProfile.hasMeaningfulElevation
            && timeline.totalDistanceMeters
                >= policy.elevationHighlightMinimumWindowMeters
        let elevationWindow = elevationEnabled
            ? max(
                policy.elevationHighlightMinimumWindowMeters,
                min(
                    policy.elevationHighlightMaximumWindowMeters,
                    timeline.totalDistanceMeters
                        * policy.elevationHighlightWindowRouteFraction
                )
            )
            : 0
        let elevationStep = elevationEnabled
            ? RouteAnalysisBudget.boundedStep(
                preferredStep: max(
                    policy.elevationHighlightMinimumStepMeters,
                    elevationWindow
                        / Double(policy.elevationHighlightStepsPerWindow)
                ),
                distanceSpan: distanceSpan,
                routePointCount: routeCount
            )
            : 0

        return SegmentDetectorSearchConfiguration(
            fastest400mDistanceMeters: 400, fastest400mStepMeters: bounded400Step,
            oneKilometerDistanceMeters: 1000, oneKilometerStepMeters: bounded1kmStep,
            oneMileDistanceMeters: RunPlaySegmentDetectorBridge.personalRecordOneMileMeters,
            oneMileStepMeters: boundedRecordStep,
            fiveKilometerDistanceMeters: RunPlaySegmentDetectorBridge.personalRecordFiveKmMeters,
            fiveKilometerStepMeters: boundedRecordStep,
            tenKilometerDistanceMeters: RunPlaySegmentDetectorBridge.personalRecordTenKmMeters,
            tenKilometerStepMeters: boundedRecordStep,
            halfMarathonDistanceMeters: RunPlaySegmentDetectorBridge.personalRecordHalfMarathonMeters,
            halfMarathonStepMeters: boundedRecordStep,
            marathonDistanceMeters: RunPlaySegmentDetectorBridge.personalRecordMarathonMeters,
            marathonStepMeters: boundedRecordStep,
            minimumValidPaceSecondsPerKilometer: 120,
            maximumValidPaceSecondsPerKilometer: 1200,
            elevationEnabled: elevationEnabled,
            elevationWindowDistanceMeters: elevationWindow,
            elevationStepMeters: elevationStep,
            maximumEvaluationsPerSearch: UInt64(
                RouteAnalysisBudget.maximumEvaluations(forRoutePointCount: routeCount)
            )
        )
    }

    private func assertClose(
        _ a: Double, _ b: Double,
        message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let tol = max(1e-9, abs(a) * 1e-12)
        XCTAssertTrue(abs(a - b) <= tol,
                      "\(message): \(a) != \(b) (tol=\(tol))",
                      file: file, line: line)
    }
}

/// Deterministic test fixtures for the bridge tests.
private enum TestFixtures {

    static func makePauseSpanningRoute() -> [RoutePoint] {
        let start = Date()
        return [
            segmentPoint(start: start, time: 0, distance: 0, segment: 0),
            segmentPoint(start: start, time: 150, distance: 500, segment: 0),
            segmentPoint(start: start, time: 1_150, distance: 500, segment: 1),
            segmentPoint(start: start, time: 1_300, distance: 1_000, segment: 1),
            segmentPoint(start: start, time: 1_600, distance: 1_500, segment: 1),
            segmentPoint(start: start, time: 1_900, distance: 2_000, segment: 1),
        ]
    }

    static func makeClimbingRoute() -> [RoutePoint] {
        let start = Date()
        return (0...10).map { i in
            let d = Double(i) * 100
            return RoutePoint(
                timestamp: start.addingTimeInterval(d * 0.25),
                latitude: 1 + d / 100_000,
                longitude: 1,
                altitudeMeters: 10 + Double(i) * 5,
                distanceFromStartMeters: d,
                elapsedSeconds: d * 0.25,
                routeSegmentIndex: 0
            )
        }
    }

    static func makeSeparatedElevationRunsRoute() -> [RoutePoint] {
        let start = Date()
        return (0..<10).map { index in
            let distance = Double(index) * 100
            let altitude: Double?
            switch index {
            case 0...3:
                altitude = 100 + Double(index) * 4
            case 4...5:
                altitude = nil
            default:
                altitude = 140 + Double(index - 6) * 5
            }
            return RoutePoint(
                timestamp: start.addingTimeInterval(distance * 0.3),
                latitude: 1 + distance / 100_000,
                longitude: 1,
                altitudeMeters: altitude,
                distanceFromStartMeters: distance,
                elapsedSeconds: distance * 0.3,
                routeSegmentIndex: 0
            )
        }
    }

    static func makeBudgetRoute() -> [RoutePoint] {
        let start = Date()
        return (0...20).map { index in
            let distance = Double(index) * 100
            return segmentPoint(
                start: start,
                time: distance * 0.3,
                distance: distance,
                segment: 0
            )
        }
    }

    private static func segmentPoint(
        start: Date, time: Double, distance: Double, segment: Int
    ) -> RoutePoint {
        RoutePoint(
            timestamp: start.addingTimeInterval(time),
            latitude: 1 + distance / 100_000,
            longitude: 1,
            altitudeMeters: 10,
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            routeSegmentIndex: segment
        )
    }
}
