import Foundation
import Testing
@testable import RunPlayCore

@Suite struct GradeAdjustedPaceTests {

    /// 10 m and 3 s between points: an active pace of 300 s/km.
    private func workout(
        meters: Int = 2_000, segment: (Double) -> Int = { _ in 0 }, altitude: (Double) -> Double?
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = stride(from: 0, through: meters, by: 10).map { meter in
            let distance = Double(meter)
            return RoutePoint(
                timestamp: start.addingTimeInterval(distance * 0.3),
                latitude: 1.3 + distance / 111_320,
                longitude: 103.8,
                altitudeMeters: altitude(distance),
                distanceFromStartMeters: distance,
                elapsedSeconds: distance * 0.3,
                routeSegmentIndex: segment(distance)
            )
        }
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Grade", startDate: start), source: .json, routePoints: points
        )
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }

    private func adjusted(_ workout: RunWorkout) -> (whole: Double?, splits: [Double?]) {
        let context = WorkoutAnalysisContext(workout: workout)
        let pace = GradeAdjustedPace(context: context)
        return (
            pace.paceSecondsPerKilometer(for: workout, timeline: context.timeline),
            workout.splits.map { pace.paceSecondsPerKilometer(for: $0) }
        )
    }

    // MARK: - Cost of running

    /// The curve falls to its minimum on a downhill of about 20% and rises on
    /// both sides of it, which a wrong sign in a coefficient would break.
    @Test func testCostIsLowestOnAModerateDownhill() throws {
        let gradients = (-45...45).map { Double($0) / 100 }
        let costs = GradeAdjustedPace.energyCost(ofGradients: gradients)
        let lowest = try #require(costs.indices.min { costs[$0] < costs[$1] })
        #expect((-0.25 ... -0.15).contains(gradients[lowest]))
        #expect(zip(costs[...lowest], costs[...lowest].dropFirst()).allSatisfy(>))
        #expect(zip(costs[lowest...], costs[lowest...].dropFirst()).allSatisfy(<))
        #expect(abs(GradeAdjustedPace.energyCost(ofGradients: [0])[0] - 3.6) < 1e-12)
    }

    @Test func testCostStaysPositiveAndTheGradientIsClamped() {
        let costs = GradeAdjustedPace.energyCost(ofGradients: (-450...450).map { Double($0) / 1_000 })
        #expect(costs.allSatisfy { $0 > 1 })
        #expect(GradeAdjustedPace.energyCost(ofGradients: [-2, 2])
            == GradeAdjustedPace.energyCost(ofGradients: [-0.45, 0.45]))
    }

    /// The measured energy costs in the Minetti et al. 2002 abstract, in
    /// J/kg/m: the polynomial has to fall within each reported range.
    @Test func testCostMatchesTheMeasuredValues() {
        let measured: [(gradient: Double, mean: Double, tolerance: Double)] = [
            (0, 3.40, 0.24),
            (-0.20, 1.73, 0.36),
            (-0.45, 3.92, 0.81),
            (0.45, 18.93, 1.74),
        ]
        let costs = GradeAdjustedPace.energyCost(ofGradients: measured.map(\.gradient))
        for (cost, value) in zip(costs, measured) {
            #expect(abs(cost - value.mean) <= value.tolerance)
        }
    }

    // MARK: - Pace

    @Test func testFlatPaceIsTheActualPace() throws {
        let run = workout { _ in 50 }
        let result = adjusted(run)
        #expect(abs(try #require(result.whole) - run.summary.averagePaceSecondsPerKilometer) < 1e-6)
        #expect(result.splits.count == 2)
        for (value, split) in zip(result.splits, run.splits) {
            #expect(abs(try #require(value) - split.paceSecondsPerKilometer) < 1e-6)
        }
    }

    @Test func testUphillIsFasterAndGentleDownhillSlowerThanActual() throws {
        // Up 5% for the first kilometre, down 5% for the second.
        let run = workout { $0 <= 1_000 ? $0 * 0.05 : 100 - $0 * 0.05 }
        let splits = adjusted(run).splits
        let costs = GradeAdjustedPace.energyCost(ofGradients: [0, 0.05, -0.05])
        #expect(try #require(splits[0]) < 300)
        #expect(try #require(splits[1]) > 300)
        // Smoothing only touches the ends of each slope.
        #expect(abs(try #require(splits[0]) - 300 * costs[0] / costs[1]) < 4)
        #expect(abs(try #require(splits[1]) - 300 * costs[0] / costs[2]) < 4)
    }

    /// Climbing 10% costs more than descending 10% saves, so an even pace over
    /// both took more energy than on the flat: the estimate is faster.
    @Test func testAnEvenPaceOverEqualHillsMatchesTheirWholeCost() throws {
        let run = workout { $0 <= 1_000 ? $0 * 0.1 : 200 - $0 * 0.1 }
        let whole = try #require(adjusted(run).whole)
        let costs = GradeAdjustedPace.energyCost(ofGradients: [0, 0.10, -0.10])
        #expect(abs(whole - 300 * 2 * costs[0] / (costs[1] + costs[2])) < 4)
        #expect(whole < 300)
    }

    /// A metre of noise from point to point must not make a flat run look hilly.
    @Test func testAltitudeNoiseOnTheFlatChangesLittle() throws {
        let run = workout { 50 + sin($0 * 1.7) }
        #expect(abs(try #require(adjusted(run).whole) - 300) < 3)
    }

    @Test func testAPauseKeepsTheValue() throws {
        let run = workout(segment: { $0 < 500 ? 0 : 1 }) { _ in 50 }
        #expect(adjusted(run).whole != nil)
        #expect(adjusted(run).splits.allSatisfy { $0 != nil })
    }

    // MARK: - No value

    @Test func testMissingElevationHasNoValue() {
        let none = adjusted(workout { _ in nil })
        #expect(none.whole == nil)
        #expect(none.splits.allSatisfy { $0 == nil })

        // The second kilometre has elevation for its first 500 m only.
        let partial = adjusted(workout { $0 <= 1_500 ? 50 : nil })
        #expect(partial.whole == nil)
        #expect(partial.splits.map { $0 != nil } == [true, false])
    }

    @Test func testRunWithoutARouteHasNoValue() {
        #expect(adjusted(RunWorkout(
            metadata: WorkoutMetadata(name: "None", startDate: .now), source: .healthKit, routePoints: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        )).whole == nil)
    }
}
