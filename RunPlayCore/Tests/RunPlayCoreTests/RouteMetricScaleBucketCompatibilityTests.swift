import XCTest
@testable import RunPlayCore

/// Compatibility cases pin the scale-bucket bridge to fixed expected values
/// and, where a complete profile is representable, check
/// `RouteMetricProfileBuilder` production output against the bridge.
final class RouteMetricScaleBucketCompatibilityTests: XCTestCase {
    private let builder = RouteMetricProfileBuilder()

    /// Keep this witness in the engine differential corpus. The C++ sort's
    /// tie order can change the raw median bit pattern for equal-weight ±0.
    func testSignedZeroTieIsReachableFromPowerProfile() throws {
        let metrics: [Double] = (0..<32).map { index in
            index == 26 ? -0.0 : [0.0, 1.0, 0.0, 2.0][index % 4]
        }
        let native = try bridge(
            metrics: metrics.map(Optional.some),
            weights: Array(repeating: 1, count: metrics.count)
        )
        let stableMedian = metrics.sorted()[15]
        XCTAssertEqual(stableMedian.bitPattern, 0)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = metrics.enumerated().flatMap { segment, power in
            (0..<2).map { offset in
                let index = segment * 2 + offset
                return RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index)),
                    latitude: 37.2 + Double(index) / 100_000,
                    longitude: -122.1,
                    distanceFromStartMeters: Double(segment + offset),
                    elapsedSeconds: Double(index),
                    powerWatts: power,
                    routeSegmentIndex: segment
                )
            }
        }
        let workout = RunWorkout(routePoints: points)
        let profile = try builder.build(
            workout: workout,
            context: WorkoutAnalysisContext(workout: workout),
            mode: .power,
            policy: RouteMetricColorPolicy(powerSmoothingHalfWindowMeters: 0, lowerQuantile: 0, upperQuantile: 1)
        )
        let result = try XCTUnwrap(profile.scale)
        let original = try XCTUnwrap(native.scale)
        XCTAssertEqual(profile.intervals.map { $0.metricValue?.bitPattern }, metrics.map { Optional($0.bitPattern) })
        XCTAssertEqual(result.median.bitPattern, original.median.bitPattern)
    }

    func testBridgeProjectsAbsentAndPresentValues() throws {
        // Absent values: every interval is no data and none is valid.
        try assertBridge(
            metrics: [nil, nil],
            weights: [1, 2],
            scale: nil,
            assignments: [
                .init(normalizedValue: nil, bucketIndex: nil),
                .init(normalizedValue: nil, bucketIndex: nil)
            ],
            validCount: 0,
            noDataCount: 2,
            coverage: 0
        )
        // Present values: scale, assignments, counts and coverage are all projected.
        try assertBridge(
            metrics: [5, 10],
            weights: [0, 2],
            scale: .init(lowerBound: 10, median: 10, upperBound: 10),
            assignments: [
                .init(normalizedValue: 0.5, bucketIndex: 3),
                .init(normalizedValue: 0.5, bucketIndex: 3)
            ],
            validCount: 1,
            noDataCount: 0,
            coverage: 2
        )
    }

    /// One row per policy parameter that the bridge converts or passes through.
    func testBridgePassesEachPolicyParameter() throws {
        let metrics: [Double?] = [1, 2, 3]
        let weights = [1.0, 2.0, 1.0]

        // Quantiles: equal lower and upper quantiles give the median for both bounds.
        try assertBridge(
            metrics: metrics,
            weights: weights,
            lower: 0.5,
            upper: 0.5,
            expectedScale: .init(lowerBound: 2, median: 2, upperBound: 2)
        )
        // Minimum span: no value span reaches an infinite minimum.
        try assertBridge(
            metrics: metrics,
            weights: weights,
            minimumSpan: .infinity,
            expectedScale: nil
        )
        // Minimum valid count: one above the three valid intervals.
        try assertBridge(
            metrics: metrics,
            weights: weights,
            minimumValid: 4,
            expectedScale: nil
        )
        // Bucket count: the smallest count. The scale keeps lower, median and
        // upper in their own fields.
        let twoBuckets = try bridge(metrics: metrics, weights: weights, bucketCount: 2)
        XCTAssertEqual(twoBuckets.scale, .init(lowerBound: 1, median: 2, upperBound: 3))
        XCTAssertEqual(twoBuckets.assignments.map(\.bucketIndex), [0, 1, 1])
    }

    func testBucketCountIntMaxIsNotNarrowed() throws {
        // Boundary: the largest `Int` bucket count reaches the engine unchanged.
        let maxNative = try bridge(metrics: [0, 1], weights: [1.0, 1.0], bucketCount: Int.max)
        XCTAssertEqual(maxNative.assignments[0].bucketIndex, 0)
        XCTAssertEqual(maxNative.assignments[1].bucketIndex, Int.max - 1)

        // Public policy still accepts Int.max without narrowing.
        let policy = RouteMetricColorPolicy(bucketCount: Int.max)
        XCTAssertEqual(policy.bucketCount, Int.max)
    }

    func testCompleteProfileHeartRateWithOverflowingIntervalDistance() throws {
        // Heart-rate mode keeps a finite metric available even when an interval
        // distance is extreme. Weights come from max(0, end - start); with
        // cumulative distances 0 and greatestFiniteMagnitude the single
        // interval weight is finite-huge. Three such independent bridge-level
        // weights still prove coverage-sum overflow; the complete profile
        // proves the production path accepts the resulting coverage.
        let huge = Double.greatestFiniteMagnitude
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        // Bridge: three greatestFiniteMagnitude weights → coverage +infinity.
        let bridgeResult = try bridge(
            metrics: [140, 145, 150],
            weights: [huge, huge, huge]
        )
        XCTAssertTrue(bridgeResult.validCoverageDistanceMeters.isInfinite)
        XCTAssertEqual(bridgeResult.validIntervalCount, 3)
        XCTAssertNotNil(bridgeResult.scale)

        // Public coverage-fraction calculation clamps +infinity to 1.
        let fraction = min(1, max(0, bridgeResult.validCoverageDistanceMeters / max(huge, 1)))
        XCTAssertEqual(fraction, 1)

        // Complete production profile with a huge finite interval weight and
        // heart-rate metrics. Smoothing disabled so values stay local.
        let points: [RoutePoint] = [
            RoutePoint(
                timestamp: start,
                latitude: 37.77,
                longitude: -122.42,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                heartRateBPM: 140,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(30),
                latitude: 37.7701,
                longitude: -122.42,
                distanceFromStartMeters: huge,
                elapsedSeconds: 30,
                heartRateBPM: 160,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(60),
                latitude: 37.7702,
                longitude: -122.42,
                distanceFromStartMeters: huge, // zero-length second interval
                elapsedSeconds: 60,
                heartRateBPM: 150,
                routeSegmentIndex: 0
            )
        ]
        let workout = RunWorkout(routePoints: points)
        let context = WorkoutAnalysisContext(workout: workout)
        let profile = try builder.build(
            workout: workout,
            context: context,
            mode: .heartRate,
            policy: RouteMetricColorPolicy(
                heartRateSmoothingHalfWindowMeters: 0,
                lowerQuantile: 0,
                upperQuantile: 1
            )
        )

        XCTAssertEqual(profile.mode, .heartRate)
        XCTAssertGreaterThan(profile.validCoverageDistanceMeters, 0)
        // totalRouteDistance is huge; coverage is huge; fraction clamps to 1.
        XCTAssertEqual(profile.validCoverageFraction, 1, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(profile.diagnostics.validIntervalCount, 1)

        // Recompute through the bridge from the production intervals.
        let values = profile.intervals.map(\.metricValue)
        let weights = profile.intervals.map {
            max(0, $0.endDistanceMeters - $0.startDistanceMeters)
        }
        let fromProfile = try bridge(
            metrics: values,
            weights: weights,
            lower: 0,
            upper: 1
        )
        XCTAssertEqual(profile.validCoverageDistanceMeters, fromProfile.validCoverageDistanceMeters)
        XCTAssertEqual(profile.diagnostics.validIntervalCount, fromProfile.validIntervalCount)
        XCTAssertEqual(profile.diagnostics.noDataIntervalCount, fromProfile.noDataIntervalCount)
    }

    // MARK: - Helpers

    private func assertBridge(
        metrics: [Double?],
        weights: [Double],
        scale: RunPlayRouteMetricNumericScale?,
        assignments: [RunPlayRouteMetricBucketAssignment],
        validCount: Int,
        noDataCount: Int,
        coverage: Double,
        lower: Double = 0,
        upper: Double = 1,
        minimumSpan: Double = 0,
        minimumValid: Int = 1,
        bucketCount: Int = 7
    ) throws {
        let native = try bridge(
            metrics: metrics,
            weights: weights,
            lower: lower,
            upper: upper,
            minimumSpan: minimumSpan,
            minimumValid: minimumValid,
            bucketCount: bucketCount
        )
        XCTAssertEqual(native.scale, scale)
        XCTAssertEqual(native.assignments, assignments)
        XCTAssertEqual(native.validIntervalCount, validCount)
        XCTAssertEqual(native.noDataIntervalCount, noDataCount)
        XCTAssertEqual(native.validCoverageDistanceMeters, coverage)
    }

    private func assertBridge(
        metrics: [Double?],
        weights: [Double],
        lower: Double = 0,
        upper: Double = 1,
        minimumSpan: Double = 0,
        minimumValid: Int = 1,
        bucketCount: Int = 7,
        expectedScale: RunPlayRouteMetricNumericScale?
    ) throws {
        let native = try bridge(
            metrics: metrics,
            weights: weights,
            lower: lower,
            upper: upper,
            minimumSpan: minimumSpan,
            minimumValid: minimumValid,
            bucketCount: bucketCount
        )
        XCTAssertEqual(native.scale, expectedScale)
    }

    private func bridge(
        metrics: [Double?],
        weights: [Double],
        lower: Double = 0,
        upper: Double = 1,
        minimumSpan: Double = 0,
        minimumValid: Int = 1,
        bucketCount: Int = 7
    ) throws -> RunPlayRouteMetricScaleBucketResult {
        try RunPlayRouteMetricScaleBucketBridge.assign(
            metricValues: metrics,
            weightsMeters: weights,
            lowerQuantile: lower,
            upperQuantile: upper,
            minimumScaleSpan: minimumSpan,
            minimumValidIntervalCount: minimumValid,
            bucketCount: bucketCount,
            cancellationCheckStride: 512,
            isCancelled: { false }
        )
    }
}
