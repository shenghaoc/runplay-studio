import Foundation
import RunPlayCore
import XCTest
@testable import RunPlayStudio

/// The library holds summaries; opening a workout reads its route from disk.
@MainActor
final class WorkoutOpeningTests: XCTestCase {
    private var root: URL!
    private var store: FileWorkoutLibraryStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutOpeningTests-\(UUID())")
        store = FileWorkoutLibraryStore(rootURL: root)
    }

    override func tearDown() async throws {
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
        XCTAssertTrue(condition())
    }

    func testStartOpensTheStoredSelectionWithItsRoute() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        XCTAssertEqual(appState.workouts, workouts.summaries)
        XCTAssertEqual(appState.selectedWorkout?.routePoints.count, 5)
        XCTAssertNil(appState.openingWorkoutID)
    }


    func testPreviousSelectionStaysUntilTheNextIsLoaded() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)

        appState.navigation.applySidebarSelection(.workout(workouts[1].id))
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[0].id)
        XCTAssertEqual(appState.navigation.sidebarSelection, .workout(workouts[1].id))

        try await wait { appState.openingWorkoutID == nil }
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[1].id)
        XCTAssertEqual(appState.replayController.state.totalDuration, 40, accuracy: 0.001)
    }

    func testTheLastOfSeveralSelectionsWins() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let appState = try await startedAppState(workouts)
        appState.openWorkout(id: workouts[1].id)
        appState.openWorkout(id: workouts[2].id)
        try await wait { appState.openingWorkoutID == nil }
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[2].id)
    }

    func testChangingWorkspaceAbandonsTheWorkoutBeingOpened() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        appState.openWorkout(id: workouts[1].id)
        appState.navigation.showTrends()
        XCTAssertNil(appState.openingWorkoutID)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(appState.workspaceMode, .trends)
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[0].id)
    }

    func testUnreadableWorkoutIsReportedAndTheSelectionStays() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        try store.deleteWorkout(id: workouts[1].id)
        appState.openWorkout(id: workouts[1].id)
        try await wait { appState.openingWorkoutID == nil }
        XCTAssertTrue(appState.showingError)
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[0].id)
        XCTAssertEqual(appState.navigation.sidebarSelection, .workout(workouts[0].id))
    }

    func testComparisonPeerIsLoadedBeforeTheWorkspaceChanges() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel
        comparison.openComparison(id: workouts[1].id)
        XCTAssertEqual(comparison.openingWorkoutID, workouts[1].id)
        XCTAssertFalse(appState.workspaceMode == .comparison)

        try await wait { comparison.openingWorkoutID == nil }
        XCTAssertTrue(appState.workspaceMode == .comparison)
        XCTAssertEqual(comparison.comparisonPair?.comparison.routePoints.count, 5)
    }

    func testDeletingTheSelectedWorkoutOpensTheNextOne() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        await appState.deleteWorkout(id: workouts[0].id)
        XCTAssertEqual(appState.workouts, [WorkoutSummary(workouts[1])])
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[1].id)
    }

    /// An edit that is saved while the old file is being read must not be
    /// undone on screen.
    func testReadThatOverlapsAChangeIsRepeated() async throws {
        let old = makeWorkout("Old name")
        var edited = old
        edited.metadata.name = "New name"
        let source = ChangingWorkoutSource(first: old, then: edited)
        let loader = WorkoutDetailLoader(store: source)
        source.duringFirstRead = { [weak loader] in loader?.workoutDidChange(edited) }
        let loaded = try await loader.workout(id: old.id)
        XCTAssertEqual(loaded.metadata.name, "New name")
        XCTAssertEqual(source.readCount, 2)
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
