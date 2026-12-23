import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RouteAlignmentQualityTests {
    private let aligner = ConstrainedDynamicTimeWarpingAligner()

    @Test func testInsufficientCoverageRejected() throws {
        // One invalid input: the coverage minimum. A coverage fraction is at
        // most 1, so a minimum above 1 fails this rule for a pair that every
        // other rule accepts (an identical 4 km pair is available under the
        // default policy). The aligned-distance rule, which `classify` checks
        // first, keeps its default; its own test is
        // `DynamicTimeWarpingRouteAlignerTests.testMinimumAlignedDistancePolicyDecidesAvailability`.
        let coveragePolicy = RouteAlignmentPolicy(minimumCoverageFraction: 1.5)
        let workout = makeWorkout(distanceMeters: 4_000, step: 20)
        let snapshot = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout),
            policy: coveragePolicy
        )
        #expect(snapshot.availability == .unavailable(.insufficientCoverage))
    }

    @Test func testDistanceWeightedStatisticsIndependentOfSamplingDensity() {
        // One high-weight interval must outweigh many tiny low-weight samples.
        let dense: [DistanceWeightedStatistics.WeightedSample] = (0..<10).map { _ in
            .init(value: 5, weight: 1)
        }
        let sparse: [DistanceWeightedStatistics.WeightedSample] = [
            .init(value: 100, weight: 200)
        ]
        let median = DistanceWeightedStatistics.weightedMedian(dense + sparse)
        // Total weight 10 at 5 and 200 at 100 → median is 100.
        #expect(abs((median ?? -1) - 100) <= 0.01)
    }

    @Test(arguments: RouteAlignmentUnavailableReason.allCases)
    func testUnavailableReasonsHaveUserFacingCopy(reason: RouteAlignmentUnavailableReason) {
        #expect(!reason.userFacingExplanation.isEmpty)
    }

    private func makeWorkout(distanceMeters: Double, step: Double) -> RunWorkout {
        let start = Date()
        var points: [RoutePoint] = []
        var d = 0.0
        while d <= distanceMeters {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(d / 3),
                latitude: 37.77 + d / 111_000,
                longitude: -122.42,
                distanceFromStartMeters: d,
                elapsedSeconds: d / 3,
                paceSecondsPerKilometer: 300
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + step)
        }
        return RunWorkout(routePoints: points)
    }
}
