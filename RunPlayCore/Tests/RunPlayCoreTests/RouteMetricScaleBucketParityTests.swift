import XCTest
@testable import RunPlayCore

final class RouteMetricScaleBucketParityTests: XCTestCase {
    private let builder = RouteMetricProfileBuilder()

    #if DEBUG
    /// Counts come from `EngineCallObserver.observing`, which scopes a tally to
    /// the closure instead of resetting process-wide state, so a concurrently
    /// running test cannot contribute to these numbers.
    func testNativeCallCountsByMode() throws {
        let workout = HotspotProfilingFixtures.makeWorkout(options: .init(
            pointCount: 120,
            seed: 97_101,
            name: "native-call-count"
        ))
        let context = WorkoutAnalysisContext(workout: workout)

        func nativeAssignCount(_ body: () throws -> Void) rethrows -> Int {
            try EngineCallObserver.observing(body).counts.routeMetricScaleBucket
        }

        XCTAssertEqual(
            try nativeAssignCount { _ = try builder.build(workout: workout, context: context, mode: .pace) },
            1
        )
        XCTAssertEqual(
            try nativeAssignCount { _ = try builder.build(workout: workout, context: context, mode: .heartRate) },
            1
        )
        XCTAssertEqual(
            try nativeAssignCount {
                _ = try builder.build(workout: workout, context: context, mode: .correctedElevation)
            },
            0,
            "corrected elevation owns Swift numeric finalization"
        )
        XCTAssertEqual(
            try nativeAssignCount { _ = try builder.build(workout: workout, context: context, mode: .solid) },
            0
        )
        // Probe builds pace + HR + power + elevation; pace, HR, and power
        // call native (elevation owns the Swift numeric finalizer).
        XCTAssertEqual(
            try nativeAssignCount { _ = try builder.probe(routePoints: workout.routePoints, context: context) },
            3
        )
    }
    #endif

    func testEachMetricModeAndElevationCustomPolicy() throws {
        let workout = HotspotProfilingFixtures.makeWorkout(options: .init(
            pointCount: 600,
            segmentCount: 7,
            stationaryWindows: true,
            pauseEvery: 73,
            seed: 81_001,
            name: "metric-parity"
        ))
        // One row per metric mode: each has its own scale direction and labels.
        for mode in [WorkoutRouteColorMode.pace, .heartRate, .correctedElevation] {
            try assertProfileInvariants(workout: workout, mode: mode)
        }

        // Corrected elevation with a custom policy: the only mode whose Swift
        // finalizer reads the span, the quantiles, the bucket count and the
        // minimum count itself. A NaN span and out-of-range quantiles reach it
        // only here.
        let custom = RouteMetricColorPolicy(
            minimumElevationSpanMeters: .nan,
            lowerQuantile: -1,
            upperQuantile: 2,
            bucketCount: 2,
            minimumValidIntervalCount: 3,
            cancellationStride: 1
        )
        try assertProfileInvariants(workout: workout, mode: .correctedElevation, policy: custom)
    }

    /// Boundary: a route at the product limit of 1,000,000 points goes
    /// through the builder and the bridge.
    func testOneMillionPointCompleteProfileParity() throws {
        try assertProfileInvariants(workout: HotspotProfilingFixtures.c5(), mode: .pace)
    }

    private func assertProfileInvariants(
        workout: RunWorkout,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy = .runningDefault
    ) throws {
        let profile = try builder.build(
            workout: workout,
            context: WorkoutAnalysisContext(workout: workout),
            mode: mode,
            policy: policy
        )
        let totalDistance = max(0, workout.routePoints.last?.distanceFromStartMeters ?? 0)
        XCTAssertEqual(profile.mode, mode)
        XCTAssertEqual(profile.totalRouteDistanceMeters, totalDistance)
        XCTAssertEqual(profile.diagnostics.intervalCount, profile.intervals.count)
        XCTAssertEqual(profile.diagnostics.bucketCount, policy.bucketCount)
        XCTAssertEqual(profile.diagnostics.policyVersion, policy.policyVersion)

        XCTAssertEqual(profile.validCoverageFraction, totalDistance > 0
            ? min(1, max(0, profile.validCoverageDistanceMeters / totalDistance))
            : 0)

        for index in profile.intervals.indices {
            let interval = profile.intervals[index]
            XCTAssertEqual(interval.endPointIndex, interval.startPointIndex + 1)
            XCTAssertEqual(interval.routeSegmentIndex, workout.routePoints[interval.startPointIndex].routeSegmentIndex)
            XCTAssertEqual(interval.routeSegmentIndex, workout.routePoints[interval.endPointIndex].routeSegmentIndex)
            XCTAssertEqual(interval.startDistanceMeters, workout.routePoints[interval.startPointIndex].distanceFromStartMeters)
            XCTAssertEqual(interval.endDistanceMeters, max(
                interval.startDistanceMeters,
                workout.routePoints[interval.endPointIndex].distanceFromStartMeters
            ))
        }

        if let scale = profile.scale {
            assertScalePresentation(scale, mode: mode)
        }
    }

    private func assertScalePresentation(
        _ scale: RouteMetricScale,
        mode: WorkoutRouteColorMode
    ) {
        switch mode {
        case .pace:
            XCTAssertEqual(scale.direction, .lowerIsBetter)
            XCTAssertEqual(scale.lowerLabel, DisplayFormatter.formatPace(scale.lowerBound))
            XCTAssertEqual(scale.medianLabel, DisplayFormatter.formatPace(scale.median))
            XCTAssertEqual(scale.upperLabel, DisplayFormatter.formatPace(scale.upperBound))
        case .heartRate:
            XCTAssertEqual(scale.direction, .higherIsMore)
            XCTAssertEqual(scale.lowerLabel, DisplayFormatter.formatHeartRate(scale.lowerBound))
            XCTAssertEqual(scale.medianLabel, DisplayFormatter.formatHeartRate(scale.median))
            XCTAssertEqual(scale.upperLabel, DisplayFormatter.formatHeartRate(scale.upperBound))
        case .power:
            XCTAssertEqual(scale.direction, .higherIsMore)
            XCTAssertEqual(scale.lowerLabel, DisplayFormatter.formatPower(scale.lowerBound))
            XCTAssertEqual(scale.medianLabel, DisplayFormatter.formatPower(scale.median))
            XCTAssertEqual(scale.upperLabel, DisplayFormatter.formatPower(scale.upperBound))
        case .correctedElevation:
            XCTAssertEqual(scale.direction, .higherIsMore)
            XCTAssertEqual(scale.lowerLabel, DisplayFormatter.formatElevation(scale.lowerBound))
            XCTAssertEqual(scale.medianLabel, DisplayFormatter.formatElevation(scale.median))
            XCTAssertEqual(scale.upperLabel, DisplayFormatter.formatElevation(scale.upperBound))
        case .solid:
            XCTFail("solid mode has no scale")
        }
    }
}
