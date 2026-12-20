import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The library holds summaries; opening a workout reads its route from disk.
@MainActor
@Suite final class WorkoutOpeningTests {
    private let root: URL
    private let store: FileWorkoutLibraryStore

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutOpeningTests-\(UUID())")
        store = FileWorkoutLibraryStore(rootURL: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(_ name: String) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: (0..<5).map { (index: Int) -> RoutePoint in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index) * 10),
                    latitude: 37 + Double(index) * 0.0002,
                    longitude: -122,
                    distanceFromStartMeters: Double(index) * 22,
                    elapsedSeconds: Double(index) * 10
                )
            },
            summary: RunSummary(totalDistanceMeters: 88, totalElapsedSeconds: 40)
        )
    }

    private func startedAppState(_ workouts: [RunWorkout]) async throws -> AppState {
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        return appState
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(condition())
    }

    @Test func testStartOpensTheStoredSelectionWithItsRoute() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        #expect(appState.workouts == workouts.summaries)
        #expect(appState.selectedWorkout?.routePoints.count == 5)
        #expect(appState.openingWorkoutID == nil)
    }


    @Test func testPreviousSelectionStaysUntilTheNextIsLoaded() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)

        appState.navigation.applySidebarSelection(.workout(workouts[1].id))
        #expect(appState.selectedWorkout?.id == workouts[0].id)
        #expect(appState.navigation.sidebarSelection == .workout(workouts[1].id))

        try await wait { appState.openingWorkoutID == nil }
        #expect(appState.selectedWorkout?.id == workouts[1].id)
        #expect(abs(appState.replayController.state.totalDuration - 40) <= 0.001)
    }

    @Test func testTheLastOfSeveralSelectionsWins() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let appState = try await startedAppState(workouts)
        appState.openWorkout(id: workouts[1].id)
        appState.openWorkout(id: workouts[2].id)
        try await wait { appState.openingWorkoutID == nil }
        #expect(appState.selectedWorkout?.id == workouts[2].id)
    }

    @Test func testChangingWorkspaceAbandonsTheWorkoutBeingOpened() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        appState.openWorkout(id: workouts[1].id)
        appState.navigation.showTrends()
        #expect(appState.openingWorkoutID == nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(appState.workspaceMode == .trends)
        #expect(appState.selectedWorkout?.id == workouts[0].id)
    }

    @Test func testUnreadableWorkoutIsReportedAndTheSelectionStays() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        try store.deleteWorkout(id: workouts[1].id)
        appState.openWorkout(id: workouts[1].id)
        try await wait { appState.openingWorkoutID == nil }
        #expect(appState.showingError)
        #expect(appState.selectedWorkout?.id == workouts[0].id)
        #expect(appState.navigation.sidebarSelection == .workout(workouts[0].id))
    }

    @Test func testComparisonPeerIsLoadedBeforeTheWorkspaceChanges() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel
        comparison.openComparison(id: workouts[1].id)
        #expect(comparison.openingWorkoutID == workouts[1].id)
        #expect(appState.workspaceMode != .comparison)

        try await wait { comparison.openingWorkoutID == nil }
        #expect(appState.workspaceMode == .comparison)
        #expect(comparison.comparisonPair?.comparison.routePoints.count == 5)
    }

    @Test func testDeletingTheSelectedWorkoutOpensTheNextOne() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        await appState.deleteWorkout(id: workouts[0].id)
        #expect(appState.workouts == [WorkoutSummary(workouts[1])])
        #expect(appState.selectedWorkout?.id == workouts[1].id)
    }

    /// An edit that is saved while the old file is being read must not be
    /// undone on screen.
    @Test func testReadThatOverlapsAChangeIsRepeated() async throws {
        let old = makeWorkout("Old name")
        var edited = old
        edited.metadata.name = "New name"
        let source = ChangingWorkoutSource(first: old, then: edited)
        let loader = WorkoutDetailLoader(store: source)
        source.duringFirstRead = { [weak loader] in loader?.workoutDidChange(edited) }
        let loaded = try await loader.workout(id: old.id)
        #expect(loaded.metadata.name == "New name")
        #expect(source.readCount == 2)
    }
}

@MainActor
private final class ChangingWorkoutSource: WorkoutLoading {
    private let first: RunWorkout
    private let then: RunWorkout
    var duringFirstRead: (() -> Void)?
    private(set) var readCount = 0

    init(first: RunWorkout, then: RunWorkout) {
        self.first = first
        self.then = then
    }

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        readCount += 1
        guard readCount == 1 else { return then }
        duringFirstRead?()
        return first
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] { [] }
}
