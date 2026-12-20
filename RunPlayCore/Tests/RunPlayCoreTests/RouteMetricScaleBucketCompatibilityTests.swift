import XCTest
@testable import RunPlayCore

/// Edge cases of the scale and bucket finalization, checked on complete
/// `RouteMetricProfileBuilder` profiles.
final class RouteMetricScaleBucketCompatibilityTests: XCTestCase {
    private let builder = RouteMetricProfileBuilder()

    /// Equal-weight `+0` and `-0` metrics tie in the sort. Equal sort keys keep
    /// source order, so the median is `+0`.
    func testSignedZeroTieIsReachableFromPowerProfile() throws {
        let metrics: [Double] = (0..<32).map { index in
            index == 26 ? -0.0 : [0.0, 1.0, 0.0, 2.0][index % 4]
        }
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
        XCTAssertEqual(profile.intervals.map { $0.metricValue?.bitPattern }, metrics.map { Optional($0.bitPattern) })
        XCTAssertEqual(result.median.bitPattern, stableMedian.bitPattern)
    }

    func testCompleteProfileHeartRateWithOverflowingIntervalDistance() throws {
        // Heart-rate mode keeps a finite metric available even when an interval
        // distance is extreme. Weights come from max(0, end - start); with
        // cumulative distances 0 and greatestFiniteMagnitude the single
        // interval weight is finite-huge, and the production path accepts the
        // resulting coverage.
        let huge = Double.greatestFiniteMagnitude
        let start = Date(timeIntervalSince1970: 1_700_000_000)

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
    }
}
