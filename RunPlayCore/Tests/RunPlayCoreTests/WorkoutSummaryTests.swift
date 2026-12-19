import Foundation
import XCTest
@testable import RunPlayCore

final class WorkoutSummaryTests: XCTestCase {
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

    func testSummaryAnswersWhatTheWorkoutAnswers() {
        var flat = makeWorkout(startDate: nil)
        flat.summary.elevationGainMeters = 0
        flat.summary.elevationLossMeters = 0
        var hilly = makeWorkout(name: nil, startDate: start.addingTimeInterval(-60))
        hilly.summary.elevationGainMeters = 40
        for workout in [flat, hilly, makeWorkout(name: "", startDate: nil, pointCount: 0)] {
            let summary = WorkoutSummary(workout)
            XCTAssertEqual(summary.displayName, workout.displayName)
            XCTAssertEqual(summary.hasCorrectedElevationTotals, workout.hasCorrectedElevationTotals)
            XCTAssertEqual(summary.pointCount, workout.pointCount)
            XCTAssertEqual(
                WorkoutLibraryEntry.canonicalStartDate(for: summary),
                WorkoutLibraryEntry.canonicalStartDate(for: workout)
            )
        }
    }

    func testReplacedRouteChangesTheSummary() {
        let workout = makeWorkout(startDate: start)
        var rerouted = workout
        rerouted.routePoints = makeWorkout(startDate: start).routePoints
        XCTAssertNotEqual(WorkoutSummary(workout), WorkoutSummary(rerouted))
    }

    func testWorkoutsLoadInTheRequestedOrderOrNotAtAll() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutSummaryTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileWorkoutLibraryStore(rootURL: root)
        let workouts = (0..<20).map { makeWorkout(name: "Run \($0)", startDate: start) }
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        let actor = WorkoutLibraryStoreActor(store: store)

        let ids = workouts.map(\.id).reversed() as [UUID]
        let loaded = try await actor.loadWorkouts(ids: ids)
        XCTAssertEqual(loaded.map(\.id), ids)
        XCTAssertEqual(loaded.first?.routePoints.count, 3)

        // An ID listed twice gets its workout at both positions.
        let repeated = [ids[0], ids[1], ids[0], ids[0]]
        let twice = try await actor.loadWorkouts(ids: repeated)
        XCTAssertEqual(twice.map(\.id), repeated)

        do {
            _ = try await actor.loadWorkouts(ids: ids + [UUID()])
            XCTFail("A missing workout must not be left out")
        } catch let error as WorkoutLibraryError {
            guard case .workoutFileMissing = error else { return XCTFail("\(error)") }
        }
    }
}
