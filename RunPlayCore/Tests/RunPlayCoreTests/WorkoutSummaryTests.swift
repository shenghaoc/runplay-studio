import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutSummaryTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeWorkout(name: String? = "Run", startDate: Date?, pointCount: Int = 3) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: startDate),
            source: .fit,
            routePoints: (0..<pointCount).map { (index: Int) -> RoutePoint in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index)),
                    latitude: 37,
                    longitude: -122 + Double(index) * 0.001,
                    elapsedSeconds: Double(index)
                )
            },
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        )
    }

    @Test(arguments: ["flat", "hilly", "empty"])
    func testSummaryAnswersWhatTheWorkoutAnswers(variant: String) {
        let workout: RunWorkout
        switch variant {
        case "flat":
            var flat = makeWorkout(startDate: nil)
            flat.summary.elevationGainMeters = 0
            flat.summary.elevationLossMeters = 0
            workout = flat
        case "hilly":
            var hilly = makeWorkout(name: nil, startDate: start.addingTimeInterval(-60))
            hilly.summary.elevationGainMeters = 40
            workout = hilly
        default:
            workout = makeWorkout(name: "", startDate: nil, pointCount: 0)
        }
        let summary = WorkoutSummary(workout)
        #expect(summary.displayName == workout.displayName)
        #expect(summary.hasCorrectedElevationTotals == workout.hasCorrectedElevationTotals)
        #expect(summary.pointCount == workout.pointCount)
        #expect(
            WorkoutLibraryEntry.canonicalStartDate(for: summary) == WorkoutLibraryEntry.canonicalStartDate(for: workout)
        )
    }

    @Test func testReplacedRouteChangesTheSummary() {
        let workout = makeWorkout(startDate: start)
        var rerouted = workout
        rerouted.routePoints = makeWorkout(startDate: start).routePoints
        #expect(WorkoutSummary(workout) != WorkoutSummary(rerouted))
    }

    @Test func testWorkoutsLoadInTheRequestedOrderOrNotAtAll() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutSummaryTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SwiftDataWorkoutLibraryStore(rootURL: root)
        let workouts = (0..<20).map { makeWorkout(name: "Run \($0)", startDate: start) }
        try store.save(WorkoutLibraryState(workoutIDs: workouts.map(\.id)), writing: workouts)
        let actor = WorkoutLibraryStoreActor(store: store)

        let ids = workouts.map(\.id).reversed() as [UUID]
        let loaded = try await actor.loadWorkouts(ids: ids)
        #expect(loaded.map(\.id) == ids)
        #expect(loaded.first?.routePoints.count == 3)

        // An ID listed twice gets its workout at both positions.
        let repeated = [ids[0], ids[1], ids[0], ids[0]]
        let twice = try await actor.loadWorkouts(ids: repeated)
        #expect(twice.map(\.id) == repeated)

        let error = await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.loadWorkouts(ids: ids + [UUID()])
        }
        guard let error, case .workoutMissing = error else {
            Issue.record("\(String(describing: error))")
            return
        }
    }
}
