import Foundation
import RunPlayCore
import XCTest
@testable import RunPlayStudio

/// The heatmap reads its routes from the library one batch at a time. Its
/// cells are those that the builder makes from the workouts in memory.
@MainActor
final class PersonalHeatmapStreamingTests: XCTestCase {
    private var root: URL!
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PersonalHeatmapStreamingTests-\(UUID())")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Twenty runs (more than one read batch), one without a route.
    private func makeLibrary() -> [RunWorkout] {
        var workouts = (0..<20).map { (index: Int) -> RunWorkout in
            let day = start.addingTimeInterval(Double(index) * 86_400)
            let points = (0..<180).map { (step: Int) -> RoutePoint in
                RoutePoint(
                    timestamp: day.addingTimeInterval(Double(step) * 5),
                    latitude: 1.30 + Double(step) * 0.00008 + Double(index % 3) * 0.001,
                    longitude: 103.80 + Double(step) * 0.00005 * Double(index % 4 + 1),
                    elapsedSeconds: Double(step) * 5
                )
            }
            return RunWorkout(
                metadata: WorkoutMetadata(name: "Run \(index)", startDate: day),
                source: .gpx,
                routePoints: points,
                summary: RunSummary(totalDistanceMeters: 1_800, totalElapsedSeconds: 900)
            )
        }
        workouts[7].routePoints = []
        return workouts
    }

    func testCellsEqualTheBuildFromWorkoutsInMemory() async throws {
        let workouts = makeLibrary()
        let store = FileWorkoutLibraryStore(rootURL: root)
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        let actor = WorkoutLibraryStoreActor(store: store)
        let vm = PersonalHeatmapViewModel(
            workoutDetails: WorkoutDetailLoader(store: actor),
            now: start,
            announcementPolicy: .silent()
        )
        for (resolution, minimum) in [(PersonalHeatmapResolution.fine, 1), (.standard, 2), (.broad, 3)] {
            vm.resolution = resolution
            vm.minimumWorkoutCount = minimum
            vm.refresh(workouts: workouts.map(WorkoutSummary.init))
            for _ in 0..<500 where vm.isComputing {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let snapshot = try XCTUnwrap(vm.snapshot)
            let expected = try PersonalHeatmapBuilder().build(
                workouts: workouts,
                configuration: PersonalHeatmapConfiguration(
                    dateFilter: .allTime,
                    cellSizeMeters: resolution.cellSizeMeters,
                    minimumWorkoutCount: minimum
                )
            )
            XCTAssertFalse(expected.cells.isEmpty)
            XCTAssertEqual(snapshot, expected)
        }
    }

    /// Cancelling a build reaches every batch being read, and no later batch
    /// is started.
    func testCancellingABuildStopsItsReads() async throws {
        let workouts = (0..<5).flatMap { _ in makeLibrary() }.filter(\.hasRoute)
        let source = HeldWorkoutSource()
        let vm = PersonalHeatmapViewModel(
            workoutDetails: WorkoutDetailLoader(store: source),
            now: start,
            announcementPolicy: .silent()
        )
        vm.refresh(workouts: workouts.map(WorkoutSummary.init))
        for _ in 0..<500 where source.startedCount < 3 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(source.startedCount, 3, "three batches are read at once")

        vm.cancel()
        for _ in 0..<500 where source.cancelledCount < 3 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(source.cancelledCount, 3)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(source.startedCount, 3, "a cancelled build starts no read")
        XCTAssertFalse(vm.isComputing)
    }
}

/// Reads that do not end until they are cancelled.
@MainActor
private final class HeldWorkoutSource: WorkoutLoading {
    private(set) var startedCount = 0
    private(set) var cancelledCount = 0

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        throw WorkoutLibraryError.workoutFileMissing(id)
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        startedCount += 1
        do {
            try await Task.sleep(nanoseconds: 30_000_000_000)
        } catch {
            cancelledCount += 1
            throw error
        }
        return []
    }
}
