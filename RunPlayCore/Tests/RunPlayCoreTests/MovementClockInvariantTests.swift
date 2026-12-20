import Foundation
import Testing
@testable import RunPlayCore

@Suite struct MovementClockInvariantTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func testSummaryDerivesStoppedTimeFromActiveAndMovingClocks() {
        let summary = RunSummary(
            totalElapsedSeconds: 100,
            totalActiveSeconds: 80,
            totalMovingSeconds: 60,
            totalStoppedSeconds: 1_000
        )

        #expect(summary.totalStoppedSeconds == 20)
    }

    @Test func testSplitDerivesStoppedTimeFromActiveAndMovingClocks() {
        let split = RunSplit(
            splitIndex: 1,
            elapsedSeconds: 100,
            activeSeconds: 80,
            movingSeconds: 60,
            stoppedSeconds: 1_000,
            paceSecondsPerKilometer: 300,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000
        )

        #expect(split.stoppedSeconds == 20)
        #expect(split.movingPaceSecondsPerKilometer == 60)
    }

    @Test func testSummaryDerivesMovingPaceAndSpeed() {
        let summary = RunSummary(
            totalDistanceMeters: 1_000,
            totalElapsedSeconds: 100,
            totalActiveSeconds: 100,
            totalMovingSeconds: 80,
            averagePaceSecondsPerKilometer: 100,
            averageSpeedMetersPerSecond: 10
        )

        #expect(summary.movingPaceSecondsPerKilometer == 80)
        #expect(summary.movingAverageSpeedMetersPerSecond == 12.5)
        #expect(summary.totalActiveSeconds == summary.totalMovingSeconds + summary.totalStoppedSeconds)
    }

    @Test func testWorkoutCodableRoundTripsMovementDiagnostics() throws {
        var workout = RunWorkout()
        workout.movementDiagnostics = MovementDiagnostics(
            reliableIntervalCount: 12,
            stoppedIntervalCount: 3,
            uncertainIntervalCount: 2,
            usedConservativeFallback: false,
            analysedPointPairCount: 17
        )

        let decoded = try JSONDecoder().decode(RunWorkout.self, from: JSONEncoder().encode(workout))
        #expect(decoded.movementDiagnostics == workout.movementDiagnostics)
    }

    @Test func testDistanceComparisonInterpolatesMovementClocksAtSelectedDistance() throws {
        let route = (0..<3).map { index in
            RoutePoint(
                timestamp: start.addingTimeInterval(Double(index) * 10),
                latitude: 1 + Double(index) * 0.01,
                longitude: 1,
                distanceFromStartMeters: Double(index) * 600,
                elapsedSeconds: Double(index) * 10
            )
        }
        let workout = RunWorkout(routePoints: route)

        let metrics = WorkoutComparisonService().metricsAtDistance(
            1_000,
            primary: workout,
            comparison: workout
        )

        #expect(
            try abs(#require(metrics.primaryMovingSeconds) - (1_000.0 / 600.0 * 10)) <= 0.001
        )
        #expect(try abs(#require(metrics.primaryStoppedSeconds) - 0) <= 0.001)
        // The overload with no contexts builds a movement profile for each side.
        #expect(
            try abs(#require(metrics.comparisonMovingSeconds) - (1_000.0 / 600.0 * 10)) <= 0.001
        )
        #expect(try abs(#require(metrics.comparisonStoppedSeconds) - 0) <= 0.001)
    }
}
