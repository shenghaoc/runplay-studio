import Foundation
import RunPlayCore
import XCTest
@testable import RunPlayStudio

/// A run is read from its file when a view needs it. These tests cover a read
/// that fails, or that ends after the user moved on.
@MainActor
final class WorkoutReadFailureTests: XCTestCase {
    private var root: URL!
    private var store: FileWorkoutLibraryStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutReadFailureTests-\(UUID())")
        store = FileWorkoutLibraryStore(rootURL: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(
        _ name: String,
        start: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> RunWorkout {
        RunWorkout(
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

    private func savedLibrary(_ workouts: [RunWorkout]) throws -> AppState {
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ))
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    private func startedAppState(_ workouts: [RunWorkout]) async throws -> AppState {
        let appState = try savedLibrary(workouts)
        await appState.start()
        return appState
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition())
    }

    // MARK: - A comparison read that ends late

    /// Compare was asked for with A selected. C is selected before B is read:
    /// C must not be paired with B.
    func testSelectingAnotherRunAbandonsTheRunBeingReadForComparison() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        XCTAssertEqual(comparison.openingWorkoutID, workouts[1].id)
        appState.selectWorkout(workouts[2])
        XCTAssertNil(comparison.openingWorkoutID)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(appState.selectedWorkout?.id, workouts[2].id)
        XCTAssertNil(comparison.comparisonWorkout)
        XCTAssertFalse(appState.workspaceMode == .comparison)
    }

    /// The first read of a comparison happens before the Compare workspace
    /// exists: the indicator over the whole workspace names it. The sidebar
    /// selection, which follows `AppState.openingWorkoutID`, stays.
    func testWorkspaceIndicatorNamesTheRunReadForComparison() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel
        XCTAssertNil(WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison))

        comparison.openComparison(id: workouts[1].id)
        XCTAssertFalse(appState.workspaceMode == .comparison)
        XCTAssertEqual(
            WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison),
            workouts[1].id
        )
        XCTAssertNil(appState.openingWorkoutID)

        try await wait { comparison.openingWorkoutID == nil }
        XCTAssertNil(WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison))
        XCTAssertTrue(appState.workspaceMode == .comparison)
    }

    /// Selecting the run that is already selected is not a new selection.
    func testSelectingTheSameRunKeepsTheComparisonRead() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        appState.selectWorkout(appState.selectedWorkout)
        XCTAssertEqual(comparison.openingWorkoutID, workouts[1].id)

        try await wait { comparison.openingWorkoutID == nil }
        XCTAssertEqual(comparison.comparisonWorkout?.id, workouts[1].id)
    }

    func testDeletingTheRunBeingReadForComparisonAbandonsIt() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        await appState.deleteWorkout(id: workouts[1].id)
        XCTAssertNil(comparison.openingWorkoutID)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(comparison.comparisonWorkout)
        XCTAssertFalse(appState.workspaceMode == .comparison)
        XCTAssertEqual(appState.workouts, [WorkoutSummary(workouts[0])])
    }

    // MARK: - Deletion

    /// The run that would be selected next cannot be read: the manifest must
    /// not name it as the selection.
    func testDeletionDoesNotSelectASuccessorThatCannotBeRead() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        try store.deleteWorkout(id: workouts[1].id)

        await appState.deleteWorkout(id: workouts[0].id)

        XCTAssertEqual(appState.workouts, [WorkoutSummary(workouts[1])])
        XCTAssertNil(appState.selectedWorkout)
        XCTAssertTrue(appState.showingError)
        XCTAssertNil(try store.loadManifest().selectedWorkoutID)
    }

    // MARK: - Heatmap

    /// A run outside the date range is not part of the heatmap, so its file
    /// is not read and cannot fail the build.
    func testHeatmapDoesNotReadRunsOutsideTheDateRange() async throws {
        let now = Date()
        let old = makeWorkout("Old", start: now.addingTimeInterval(-400 * 86_400))
        let recent = makeWorkout("Recent", start: now.addingTimeInterval(-86_400))
        let appState = try await startedAppState([recent, old])
        try store.deleteWorkout(id: old.id)
        let heatmap = appState.personalHeatmap

        heatmap.datePreset = .last30Days
        heatmap.refresh(workouts: appState.workouts)
        try await wait { heatmap.loadState != .loading }

        XCTAssertEqual(heatmap.loadState, .ready)
        XCTAssertEqual(heatmap.snapshot?.statistics.includedWorkoutCount, 1)

        // All Time needs the unreadable run, and says so.
        heatmap.datePreset = .allTime
        heatmap.refresh(workouts: appState.workouts)
        try await wait { heatmap.loadState != .loading }
        guard case .failed = heatmap.loadState else {
            return XCTFail("expected a failed build, got \(heatmap.loadState)")
        }
    }

    // MARK: - Route direction pass

    private func groupedOrganization(for runs: [RunWorkout]) -> WorkoutLibraryOrganizationSnapshot {
        let group = WorkoutRouteGroup(
            id: UUID(),
            name: "Park Loop",
            representativeSummary: WorkoutRouteGroupSummary(
                workoutID: runs[0].id,
                startDate: runs[0].metadata.startDate,
                facts: RouteGroupingRouteFacts(workout: runs[0])
            )
        )
        let assignments = runs.map {
            WorkoutRouteGroupAssignment(workoutID: $0.id, groupID: group.id)
        }
        return WorkoutLibraryOrganizationSnapshot(
            routeGroups: [group],
            routeGroupAssignments: assignments
        )
    }

    /// A member that could not be read has no direction yet: the next refresh
    /// of the same group must read it again. A complete pass is kept.
    func testDirectionPassWithAnUnreadMemberRunsAgain() async throws {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let source = SwitchableWorkoutSource(runs)
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: source))
        let organization = groupedOrganization(for: runs)

        source.unreadable = [runs[2].id]
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        viewModel.selectedGroupID = viewModel.rows[0].id
        try await wait { source.attempts[runs[2].id] == 1 && viewModel.reversalFlags.count == 2 }

        // The file is readable again.
        source.unreadable = []
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        try await wait { viewModel.reversalFlags.count == 3 }
        XCTAssertEqual(source.attempts[runs[2].id], 2)

        // Nothing is missing now, so the same group is not read again.
        let attempts = source.attempts
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(source.attempts, attempts)
    }

    // MARK: - A change that could not be saved

    /// A backfill computed new values and the save failed. Opening the run
    /// must give those values, not the older file, until a save succeeds.
    func testChangeThatCouldNotBeSavedStaysInMemoryUntilASaveSucceeds() async throws {
        let onDisk = makeWorkout("Run")
        var computed = onDisk
        computed.metadata.name = "Computed"
        let source = SwitchableWorkoutSource([onDisk])
        let loader = WorkoutDetailLoader(store: source)

        loader.workoutDidChange(computed, isSaved: false)
        XCTAssertTrue(loader.hasUnwrittenChanges(id: onDisk.id))
        let opened = try await loader.workout(id: onDisk.id)
        XCTAssertEqual(opened.metadata.name, "Computed")
        let listed = try await loader.workouts(ids: [onDisk.id])
        XCTAssertEqual(listed.map(\.metadata.name), ["Computed"])
        XCTAssertNil(source.attempts[onDisk.id])

        // The next pass saves it: the file is the newest version again.
        source.replace(computed)
        loader.workoutDidChange(computed, isSaved: true)
        XCTAssertFalse(loader.hasUnwrittenChanges(id: onDisk.id))
        XCTAssertNil(loader.workoutInMemory(id: onDisk.id))
        let reopened = try await loader.workout(id: onDisk.id)
        XCTAssertEqual(reopened.metadata.name, "Computed")
        XCTAssertEqual(source.attempts[onDisk.id], 1)
    }

    // MARK: - Session restore

    /// The saved session compares A with B. B is in the library but its file
    /// cannot be read at launch. The single-run workspace shown instead must
    /// not replace the saved session, so a later launch can restore the
    /// comparison. The user's next change is saved as usual.
    func testRestoreThatCannotReadTheComparedRunKeepsTheSavedSession() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try savedLibrary(workouts)
        let saved = AppSessionSnapshot(
            destination: .comparison,
            comparison: AppSessionComparisonState(peerWorkoutID: workouts[1].id)
        )
        let fileStore = store!
        let peerID = workouts[1].id
        // The session loads after the library: the file goes missing between.
        let sessionStore = SessionStoreSpy(snapshot: saved) { try? fileStore.deleteWorkout(id: peerID) }
        let controller = AppSessionController(appState: appState, store: sessionStore, structuralSaveDelay: 1_000_000)
        appState.sessionController = controller

        await controller.startIfNeeded()
        XCTAssertEqual(appState.workspaceMode, .workout)
        XCTAssertTrue(controller.keepsSavedSession)

        await controller.flush()
        try await Task.sleep(nanoseconds: 50_000_000)
        var saveCount = await sessionStore.saveCount
        XCTAssertEqual(saveCount, 0)
        var stored = await sessionStore.storedSnapshot
        XCTAssertEqual(stored?.destination, .comparison)

        appState.navigation.showTrends()
        XCTAssertFalse(controller.keepsSavedSession)
        await controller.flush()
        saveCount = await sessionStore.saveCount
        XCTAssertEqual(saveCount, 1)
        stored = await sessionStore.storedSnapshot
        XCTAssertEqual(stored?.destination, .trends)
    }

    /// A compared run that is no longer in the library is a real repair: the
    /// repaired session is saved.
    func testRestoreWithoutTheComparedRunInTheLibraryRepairsTheSession() async throws {
        let workouts = [makeWorkout("A")]
        let appState = try savedLibrary(workouts)
        let sessionStore = SessionStoreSpy(snapshot: AppSessionSnapshot(
            destination: .comparison,
            comparison: AppSessionComparisonState(peerWorkoutID: UUID())
        ))
        let controller = AppSessionController(appState: appState, store: sessionStore, structuralSaveDelay: 1_000_000)
        appState.sessionController = controller

        await controller.startIfNeeded()
        XCTAssertFalse(controller.keepsSavedSession)
        await controller.flush()
        let stored = await sessionStore.storedSnapshot
        XCTAssertEqual(stored?.destination, .workout)
    }
}

/// Workouts by ID, some of which can be made unreadable.
@MainActor
private final class SwitchableWorkoutSource: WorkoutLoading {
    private var workouts: [UUID: RunWorkout]
    var unreadable: Set<UUID> = []
    private(set) var attempts: [UUID: Int] = [:]

    init(_ workouts: [RunWorkout]) {
        self.workouts = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
    }

    func replace(_ workout: RunWorkout) {
        workouts[workout.id] = workout
    }

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        attempts[id, default: 0] += 1
        guard !unreadable.contains(id), let workout = workouts[id] else {
            throw WorkoutLibraryError.workoutFileMissing(id)
        }
        return workout
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        var loaded: [RunWorkout] = []
        for id in ids {
            loaded.append(try await loadWorkout(id: id))
        }
        return loaded
    }
}

private actor SessionStoreSpy: AppSessionStoring {
    private(set) var storedSnapshot: AppSessionSnapshot?
    private(set) var saveCount = 0
    private let onLoad: @Sendable () -> Void

    init(snapshot: AppSessionSnapshot?, onLoad: @escaping @Sendable () -> Void = {}) {
        storedSnapshot = snapshot
        self.onLoad = onLoad
    }

    func load() async -> AppSessionSnapshot? {
        onLoad()
        return storedSnapshot
    }

    func save(_ snapshot: AppSessionSnapshot) async throws {
        storedSnapshot = snapshot
        saveCount += 1
    }
}
