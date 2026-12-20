import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutAnalyzerTests {

    @Test func testCalculateSummaryEmptyPoints() {
        let workout = RunWorkout(routePoints: [])
        var mutableWorkout = workout
        let analyzer = WorkoutAnalyzer()
        analyzer.analyze(&mutableWorkout)

        #expect(mutableWorkout.summary.totalDistanceMeters == 0)
        #expect(mutableWorkout.summary.totalElapsedSeconds == 0)
    }

    @Test func testElevationCalculation() {
        var points = createSamplePoints(count: 50, totalDistance: 1000, totalSeconds: 300)
        // Add altitude data
        for i in 0..<points.count {
            points[i].altitudeMeters = Double(i) * 2 // 0m to 98m
        }

        var workout = RunWorkout(routePoints: points)
        let analyzer = WorkoutAnalyzer()
        analyzer.analyze(&workout)

        #expect(abs(workout.summary.elevationGainMeters - 98) <= 3)
        #expect(abs(workout.summary.elevationLossMeters - 0) <= 0.1)
    }

    @Test func testFlatAltitudeJitterDoesNotInflateSummaryGainOrLoss() {
        var points = createSamplePoints(count: 101, totalDistance: 1_000, totalSeconds: 300)
        let jitter = [-1.0, 0, 1, 0]
        for index in points.indices {
            points[index].altitudeMeters = 100 + jitter[index % jitter.count]
        }
        var workout = RunWorkout(routePoints: points)

        WorkoutAnalyzer().analyze(&workout)

        #expect(abs(workout.summary.elevationGainMeters - 0) <= 1)
        #expect(abs(workout.summary.elevationLossMeters - 0) <= 1)
    }

    @Test func testNoAltitudeIsRetainedAsUnavailableQualityWarning() throws {
        var points = createSamplePoints(count: 10, totalDistance: 100, totalSeconds: 30)
        for index in points.indices {
            points[index].altitudeMeters = nil
        }
        var workout = RunWorkout(routePoints: points)

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .useSuppliedDistancesWhenValid
        )

        #expect(workout.summary.elevationGainMeters == 0)
        #expect(workout.analysisWarnings.contains(.insufficientReliableElevation))
    }

    // MARK: - Helpers

    private func createSamplePoints(count: Int, totalDistance: Double, totalSeconds: Double) -> [RoutePoint] {
        var points: [RoutePoint] = []
        let startDate = Date()

        for i in 0..<count {
            let fraction = Double(i) / Double(count - 1)
            let point = RoutePoint(
                timestamp: startDate.addingTimeInterval(fraction * totalSeconds),
                latitude: 37.7749 + fraction * 0.01,
                longitude: -122.4194 + fraction * 0.01,
                altitudeMeters: 10 + sin(fraction * .pi * 2) * 5,
                distanceFromStartMeters: fraction * totalDistance,
                elapsedSeconds: fraction * totalSeconds
            )
            points.append(point)
        }

        return points
    }
}
