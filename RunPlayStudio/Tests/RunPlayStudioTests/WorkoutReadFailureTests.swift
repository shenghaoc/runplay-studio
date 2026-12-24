import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// A run is read from the library when a view needs it. These tests cover a read
/// that fails, or that ends after the user moved on.
@Suite final class WorkoutReadFailureTests {
    private let root: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkoutReadFailureTests-\(UUID())")
        store = SwiftDataWorkoutLibraryStore(rootURL: root)
    }

    deinit {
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
        try store.save(WorkoutLibraryState(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ), writing: workouts)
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

    // MARK: - A comparison read that ends late

    /// Compare was asked for with A selected. C is selected before B is read:
    /// C must not be paired with B.
    @Test func testSelectingAnotherRunAbandonsTheRunBeingReadForComparison() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        let opening = comparison.openingTask
        #expect(comparison.openingWorkoutID == workouts[1].id)
        appState.selectWorkout(workouts[2])
        #expect(comparison.openingWorkoutID == nil)

        await opening?.value
        #expect(appState.selectedWorkout?.id == workouts[2].id)
        #expect(comparison.comparisonWorkout == nil)
        #expect(appState.workspaceMode != .comparison)
    }

    /// The first read of a comparison happens before the Compare workspace
    /// exists: the indicator over the whole workspace names it. The sidebar
    /// selection, which follows `AppState.openingWorkoutID`, stays.
    @Test func testWorkspaceIndicatorNamesTheRunReadForComparison() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel
        #expect(WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison) == nil)

        comparison.openComparison(id: workouts[1].id)
        #expect(appState.workspaceMode != .comparison)
        #expect(
            WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison) == workouts[1].id
        )
        #expect(appState.openingWorkoutID == nil)

        await comparison.openingTask?.value
        #expect(WorkspaceOpeningRunIndicator.openingRunID(selection: appState, comparison: comparison) == nil)
        #expect(appState.workspaceMode == .comparison)
    }

    /// Selecting the run that is already selected is not a new selection.
    @Test func testSelectingTheSameRunKeepsTheComparisonRead() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        let opening = comparison.openingTask
        appState.selectWorkout(appState.selectedWorkout)
        #expect(comparison.openingWorkoutID == workouts[1].id)

        await opening?.value
        #expect(comparison.comparisonWorkout?.id == workouts[1].id)
    }

    @Test func testDeletingTheRunBeingReadForComparisonAbandonsIt() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        let comparison = appState.comparisonViewModel

        comparison.openComparison(id: workouts[1].id)
        let opening = comparison.openingTask
        await appState.deleteWorkout(id: workouts[1].id)
        #expect(comparison.openingWorkoutID == nil)

        await opening?.value
        #expect(comparison.comparisonWorkout == nil)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.workouts == [WorkoutSummary(workouts[0])])
    }

    // MARK: - Deletion

    /// The run that would be selected next cannot be read: the library must
    /// not name it as the selection.
    @Test func testDeletionDoesNotSelectASuccessorThatCannotBeRead() async throws {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let appState = try await startedAppState(workouts)
        try store.damageData(of: workouts[1].id)

        await appState.deleteWorkout(id: workouts[0].id)

        #expect(appState.workouts == [WorkoutSummary(workouts[1])])
        #expect(appState.selectedWorkout == nil)
        #expect(appState.showingError)
        #expect(try #require(try store.loadState()).selectedWorkoutID == nil)
    }

    // MARK: - Heatmap

    /// A run outside the date range is not read. One that is needed but cannot
    /// be read is left out and counted; the other runs keep their heatmap.
    @Test func testHeatmapDoesNotReadRunsOutsideTheDateRange() async throws {
        let now = Date()
        let old = makeWorkout("Old", start: now.addingTimeInterval(-400 * 86_400))
        let recent = makeWorkout("Recent", start: now.addingTimeInterval(-86_400))
        let appState = try await startedAppState([recent, old])
        try store.damageData(of: old.id)
        let heatmap = appState.personalHeatmap

        heatmap.datePreset = .last30Days
        heatmap.refresh(workouts: appState.workouts)
        await heatmap.computeTask?.value

        #expect(heatmap.loadState == .ready)
        #expect(heatmap.snapshot?.statistics.includedWorkoutCount == 1)
        #expect(heatmap.unreadableRunCount == 0)

        // All Time needs the unreadable run.
        heatmap.datePreset = .allTime
        heatmap.refresh(workouts: appState.workouts)
        await heatmap.computeTask?.value
        #expect(heatmap.loadState == .ready)
        #expect(heatmap.snapshot?.statistics.includedWorkoutCount == 1)
        #expect(heatmap.unreadableRunCount == 1)

        // The count belongs to the build on screen.
        heatmap.datePreset = .last30Days
        heatmap.refresh(workouts: appState.workouts)
        #expect(heatmap.unreadableRunCount == 0)

        // Nothing is left to draw when no run can be read.
        heatmap.datePreset = .custom
        heatmap.customStartDate = now.addingTimeInterval(-401 * 86_400)
        heatmap.customEndDate = now.addingTimeInterval(-399 * 86_400)
        heatmap.refresh(workouts: appState.workouts)
        await heatmap.computeTask?.value
        guard case .failed = heatmap.loadState else {
            Issue.record("expected a failed build, got \(heatmap.loadState)")
            return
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
    @Test func testDirectionPassWithAnUnreadMemberRunsAgain() async throws {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let source = SwitchableWorkoutSource(runs)
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: source))
        let organization = groupedOrganization(for: runs)

        source.unreadable = [runs[2].id]
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        viewModel.selectedGroupID = viewModel.rows[0].id
        await viewModel.reversalTask?.value

        // The run is readable again.
        source.unreadable = []
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        await viewModel.reversalTask?.value
        #expect(source.attempts[runs[2].id] == 2)

        // Nothing is missing now, so the same group is not read again.
        let attempts = source.attempts
        viewModel.refresh(workouts: runs.summaries, organization: organization)
        await viewModel.reversalTask?.value
        #expect(source.attempts == attempts)
    }

    // MARK: - A change that could not be saved

    /// A backfill computed new values and the save failed. Opening the run
    /// must give those values, not the older data, until a save succeeds.
    @Test func testChangeThatCouldNotBeSavedStaysInMemoryUntilASaveSucceeds() async throws {
        let stored = makeWorkout("Run")
        var computed = stored
        computed.metadata.name = "Computed"
        let source = SwitchableWorkoutSource([stored])
        let loader = WorkoutDetailLoader(store: source)

        loader.workoutDidChange(computed, isSaved: false)
        #expect(loader.hasUnwrittenChanges(id: stored.id))
        let opened = try await loader.workout(id: stored.id)
        #expect(opened.metadata.name == "Computed")
        let listed = try await loader.workouts(ids: [stored.id])
        #expect(listed.map(\.metadata.name) == ["Computed"])
        #expect(source.attempts[stored.id] == nil)

        // The next pass saves it: the store has the newest version again.
        source.replace(computed)
        loader.workoutDidChange(computed, isSaved: true)
        #expect(!loader.hasUnwrittenChanges(id: stored.id))
        #expect(loader.workoutInMemory(id: stored.id) == nil)
        let reopened = try await loader.workout(id: stored.id)
        #expect(reopened.metadata.name == "Computed")
        #expect(source.attempts[stored.id] == 1)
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
            throw WorkoutLibraryError.workoutMissing(id)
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
