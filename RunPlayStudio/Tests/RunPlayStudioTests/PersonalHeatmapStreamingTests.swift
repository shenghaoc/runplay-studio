import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The heatmap reads its routes from the library one batch at a time. Its
/// cells are those that the builder makes from the workouts in memory.
@Suite(.timeLimit(.minutes(1))) final class PersonalHeatmapStreamingTests {
    private let root: URL
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PersonalHeatmapStreamingTests-\(UUID())")
    }

    deinit {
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

    @Test func testCellsEqualTheBuildFromWorkoutsInMemory() async throws {
        let workouts = makeLibrary()
        let store = SwiftDataWorkoutLibraryStore(rootURL: root)
        try store.save(WorkoutLibraryState(workoutIDs: workouts.map(\.id)), writing: workouts)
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
            await vm.computeTask?.value
            let snapshot = try #require(vm.snapshot)
            let expected = try PersonalHeatmapBuilder().build(
                workouts: workouts,
                configuration: PersonalHeatmapConfiguration(
                    dateFilter: .allTime,
                    cellSizeMeters: resolution.cellSizeMeters,
                    minimumWorkoutCount: minimum
                )
            )
            #expect(!expected.cells.isEmpty)
            #expect(snapshot == expected)
        }
    }

    /// Cancelling a build reaches every batch being read, and no later batch
    /// is started.
    @Test func testCancellingABuildStopsItsReads() async throws {
        let workouts = (0..<5).flatMap { _ in makeLibrary() }.filter(\.hasRoute)
        let source = HeldWorkoutSource()
        let vm = PersonalHeatmapViewModel(
            workoutDetails: WorkoutDetailLoader(store: source),
            now: start,
            announcementPolicy: .silent()
        )
        var started = source.started.makeAsyncIterator()
        var cancelled = source.cancelled.makeAsyncIterator()
        vm.refresh(workouts: workouts.map(WorkoutSummary.init))
        for _ in 0..<3 { _ = await started.next() }
        #expect(source.startedCount == 3, "three batches are read at once")

        // `cancel()` clears the handle, so take it first.
        let build = try #require(vm.computeTask)
        vm.cancel()
        for _ in 0..<3 { _ = await cancelled.next() }
        #expect(source.cancelledCount == 3)
        await build.value
        #expect(source.startedCount == 3, "a cancelled build starts no read")
        #expect(!vm.isComputing)
    }
}

/// Reads that do not end until they are cancelled.
@MainActor
private final class HeldWorkoutSource: WorkoutLoading {
    let started: AsyncStream<Void>
    let cancelled: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let cancelledContinuation: AsyncStream<Void>.Continuation
    private let gate = TestCancellationGate()
    private(set) var startedCount = 0
    private(set) var cancelledCount = 0

    init() {
        let startedPair = AsyncStream<Void>.makeStream()
        started = startedPair.stream
        startedContinuation = startedPair.continuation
        let cancelledPair = AsyncStream<Void>.makeStream()
        cancelled = cancelledPair.stream
        cancelledContinuation = cancelledPair.continuation
    }

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        throw WorkoutLibraryError.workoutMissing(id)
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        startedCount += 1
        startedContinuation.yield()
        do {
            try await gate.suspendUntilCancelled()
        } catch {
            cancelledCount += 1
            cancelledContinuation.yield()
            throw error
        }
        return []
    }
}
