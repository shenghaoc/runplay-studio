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

    /// A grouping-version bump must regroup on its own: a membership
    /// record of an older algorithm version counts as pending, so opening
    /// Routes starts the backfill, which reassigns it at the current
    /// version. (An ungrouped older record may be a user's removal, so it
    /// is kept; route grouping's store tests cover that.)
    func testOldVersionRouteRecordsStartTheBackfill() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        var manifest = WorkoutLibraryManifest(workoutIDs: workouts.map(\.id), selectedWorkoutID: workouts[0].id)
        let group = WorkoutRouteGroup(representativeSummary: WorkoutRouteGroupSummary(
            workoutID: workouts[0].id,
            startDate: workouts[0].metadata.startDate,
            facts: RouteGroupingRouteFacts(workout: workouts[0])
        ))
        manifest.routeGroups = [group]
        manifest.routeGroupAssignments = workouts.map {
            WorkoutRouteGroupAssignment(workoutID: $0.id, groupID: group.id, algorithmVersion: 1)
        }
        try store.saveManifest(manifest)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let routes = appState.routeGroupsViewModel

        appState.navigation.showRouteGroups()
        XCTAssertEqual(routes.pendingAssignmentCount, 2, "older-version records are pending")
        try await wait { !routes.isRouteGroupPassRunning && routes.pendingAssignmentCount == 0 }
        let assignments = try store.loadManifest().routeGroupAssignments
        XCTAssertEqual(assignments.map(\.algorithmVersion), [2, 2])
    }

    /// After an update the library opens at once on the stored summaries,
    /// with the window usable, and the outdated runs are upgraded behind it.
    func testOutdatedRunsAreUpgradedInTheBackgroundAfterStart() async throws {
        var workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        for index in workouts.indices {
            workouts[index].normalizationVersion = RunWorkout.legacyNormalizationVersion
        }
        let appState = try await startedAppState(workouts)

        XCTAssertEqual(appState.operationState, .idle, "the window is usable during the upgrade")
        XCTAssertEqual(appState.libraryUpgradeProgress, LibraryUpgradeProgress(completed: 0, total: 3))
        XCTAssertEqual(appState.workouts, workouts.summaries, "the stored summaries show first")
        XCTAssertEqual(appState.selectedWorkout?.normalizationVersion, RunWorkout.currentNormalizationVersion,
                       "an opened run is upgraded in memory")

        await appState.libraryLoader.waitForLibraryUpgrade()

        XCTAssertNil(appState.libraryUpgradeProgress)
        let saved = try workouts.map { try store.loadWorkout(id: $0.id) }
        XCTAssertEqual(saved.map(\.normalizationVersion), Array(repeating: RunWorkout.currentNormalizationVersion, count: 3))
        XCTAssertEqual(appState.workouts, saved.summaries, "each row shows its upgraded summary")
        XCTAssertNil(appState.errorMessage)
    }

    /// Routes opened during the upgrade keeps the existing groups and waits:
    /// grouping a run before its upgrade would stamp a current record from
    /// its previous distances. Once the upgrade ends the backfill reassigns
    /// the records of the older algorithm version.
    func testRoutesWaitForTheUpgradeBeforeRegrouping() async throws {
        var workouts = [makeWorkout("A"), makeWorkout("B")]
        for index in workouts.indices {
            workouts[index].normalizationVersion = RunWorkout.legacyNormalizationVersion
            try store.saveWorkout(workouts[index])
        }
        var manifest = WorkoutLibraryManifest(workoutIDs: workouts.map(\.id), selectedWorkoutID: workouts[0].id)
        let group = WorkoutRouteGroup(representativeSummary: WorkoutRouteGroupSummary(
            workoutID: workouts[0].id,
            startDate: workouts[0].metadata.startDate,
            facts: RouteGroupingRouteFacts(workout: workouts[0])
        ))
        manifest.routeGroups = [group]
        manifest.routeGroupAssignments = workouts.map {
            WorkoutRouteGroupAssignment(workoutID: $0.id, groupID: group.id, algorithmVersion: 1)
        }
        try store.saveManifest(manifest)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let routes = appState.routeGroupsViewModel

        appState.navigation.showRouteGroups()
        XCTAssertTrue(routes.isWaitingForLibraryUpgrade)
        XCTAssertEqual(routes.pendingAssignmentCount, 2, "older-version records are pending")
        XCTAssertFalse(routes.isRouteGroupPassRunning, "no regroup while runs are outdated")

        await appState.libraryLoader.waitForLibraryUpgrade()
        XCTAssertFalse(routes.isWaitingForLibraryUpgrade)
        try await wait { !routes.isRouteGroupPassRunning && routes.pendingAssignmentCount == 0 }
        let assignments = try store.loadManifest().routeGroupAssignments
        XCTAssertEqual(assignments.map(\.algorithmVersion), [2, 2])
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
        XCTAssertFalse(appState.isComparing)

        try await wait { comparison.openingWorkoutID == nil }
        XCTAssertTrue(appState.isComparing)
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
