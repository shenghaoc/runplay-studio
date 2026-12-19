import Foundation
import RunPlayCore

/// What workspace navigation needs from the application state.
@MainActor
protocol WorkspaceNavigationHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var selectedWorkout: RunWorkout? { get }
    /// The workout being loaded to become the selection.
    var openingWorkoutID: UUID? { get }
    var workspaceMode: AppWorkspaceMode { get set }
    var highlightedWorkoutRange: HighlightedWorkoutRange? { get set }
    var workoutDetailTabRaw: String { get set }
    func workout(id: UUID) -> WorkoutSummary?
    /// Load a workout and select it, then run `then`.
    func openWorkout(id: UUID, persistSelection: Bool, then: (() -> Void)?)
    func cancelOpening()
    /// The workout with its route; a failure is reported.
    func loadWorkout(id: UUID) async -> RunWorkout?
    @discardableResult
    func syncLibraryIndex() -> WorkoutLibraryOrganizationSnapshot
    func requestSessionSave(replay: Bool)
}

/// Moves between the workout, comparison and library-level workspaces.
///
/// Each transition cancels the work the workspace being left owns, and
/// opening a workspace starts the work it needs. The workspace mode itself
/// stays published by the application state.
@MainActor
final class WorkspaceNavigationModel {
    weak var host: (any WorkspaceNavigationHost)?

    private let comparisonViewModel: ComparisonViewModel
    private let personalHeatmap: PersonalHeatmapViewModel
    private let trends: TrendsViewModel
    private let personalRecords: PersonalRecordsViewModel
    private let trainingLoad: TrainingLoadModel
    private let routeGroupsViewModel: RouteGroupsViewModel
    private let workoutLibrary: WorkoutLibraryViewModel
    private let libraryOrganization: LibraryOrganizationModel
    private let replayController: ReplayController

    init(
        comparisonViewModel: ComparisonViewModel,
        personalHeatmap: PersonalHeatmapViewModel,
        trends: TrendsViewModel,
        personalRecords: PersonalRecordsViewModel,
        trainingLoad: TrainingLoadModel,
        routeGroupsViewModel: RouteGroupsViewModel,
        workoutLibrary: WorkoutLibraryViewModel,
        libraryOrganization: LibraryOrganizationModel,
        replayController: ReplayController
    ) {
        self.comparisonViewModel = comparisonViewModel
        self.personalHeatmap = personalHeatmap
        self.trends = trends
        self.personalRecords = personalRecords
        self.trainingLoad = trainingLoad
        self.routeGroupsViewModel = routeGroupsViewModel
        self.workoutLibrary = workoutLibrary
        self.libraryOrganization = libraryOrganization
        self.replayController = replayController
    }

    private var workspaceMode: AppWorkspaceMode {
        get { host?.workspaceMode ?? .workout }
        set { host?.workspaceMode = newValue }
    }

    private var workouts: [WorkoutSummary] {
        host?.workouts ?? []
    }

    private var selectedWorkout: RunWorkout? {
        host?.selectedWorkout
    }

    private func workout(id: UUID) -> WorkoutSummary? {
        host?.workout(id: id)
    }

    private func openWorkout(id: UUID, then: (() -> Void)? = nil) {
        host?.openWorkout(id: id, persistSelection: true, then: then)
    }

    private func syncLibraryIndex() {
        host?.syncLibraryIndex()
    }

    private func requestSessionSave() {
        host?.requestSessionSave(replay: false)
    }

    /// Native sidebar selection derived from workspace mode and selected workout.
    var sidebarSelection: SidebarSelection? {
        if let id = host?.openingWorkoutID {
            return .workout(id)
        }
        switch workspaceMode {
        case .personalHeatmap:
            return .personalHeatmap
        case .trends:
            return .trends
        case .personalRecords:
            return .personalRecords
        case .routeGroups:
            return .routeGroups
        case .workoutLibrary:
            if case .smartCollection(let id, _) = workoutLibrary.queryContext {
                return .smartCollection(id)
            }
            return .allRuns
        case .workout, .comparison:
            if let id = selectedWorkout?.id {
                return .workout(id)
            }
            return nil
        }
    }

    /// Apply a sidebar selection change (keyboard, click, or VoiceOver).
    func applySidebarSelection(_ selection: SidebarSelection?) {
        switch selection {
        case .allRuns:
            showWorkoutLibrary(restoreManualQuery: true)
        case .personalHeatmap:
            showPersonalHeatmap()
        case .trends:
            showTrends()
        case .personalRecords:
            showPersonalRecords()
        case .routeGroups:
            showRouteGroups()
        case .smartCollection(let id):
            showSmartCollection(id: id)
        case .workout(let id):
            if workout(id: id) != nil {
                openWorkout(id: id)
            }
        case .none:
            break
        }
    }

    /// The session destination for the current workspace; the library is a
    /// smart collection when one is active.
    func sessionDestination() -> AppSessionDestination {
        switch workspaceMode {
        case .workout:
            return .workout
        case .comparison:
            return .comparison
        case .personalHeatmap:
            return .personalHeatmap
        case .trends:
            return .trends
        case .personalRecords:
            return .personalRecords
        case .routeGroups:
            return .routeGroups
        case .workoutLibrary:
            if case .smartCollection(let id, _) = workoutLibrary.queryContext {
                return .smartCollection(id)
            } else {
                return .allRuns
            }
        }
    }

    /// Opens the restored workspace and starts the work it owns.
    ///
    /// - Returns: False when the restore could not finish: the compared run is
    ///   in the library but could not be read. The saved session then still
    ///   describes what the user left, and must not be replaced by the
    ///   workspace shown instead.
    @discardableResult
    func restoreWorkspace(
        _ destination: AppSessionDestination,
        comparison: AppSessionComparisonState?
    ) async -> Bool {
        switch destination {
        case .workout:
            workspaceMode = .workout
        case .allRuns, .smartCollection:
            workspaceMode = .workoutLibrary
        case .personalHeatmap:
            workspaceMode = .personalHeatmap
            personalHeatmap.refresh(workouts: workouts)
        case .trends:
            workspaceMode = .trends
            refreshTrends()
            // Restoring into Trends is an open, not a navigation, so it never
            // passes through `showTrends()`. Without this, a pass interrupted
            // by a quit never resumes for someone who relaunches straight
            // back into Trends: the chart silently models only the workouts
            // that happened to finish. Session restore runs after the
            // library-first startup sequence, so the `hasPersistedLibrary`
            // guard inside is already satisfiable here.
            trainingLoad.startTrainingLoadBackfillIfNeeded()
        case .personalRecords:
            workspaceMode = .personalRecords
            personalRecords.refreshPersonalRecords()
            personalRecords.startPersonalRecordsBackfillIfNeeded()
        case .routeGroups:
            workspaceMode = .routeGroups
            routeGroupsViewModel.refreshRouteGroups()
            routeGroupsViewModel.startRouteGroupBackfillIfNeeded()
        case .comparison:
            return await restoreComparison(comparison)
        }
        return true
    }

    private func restoreComparison(_ comparison: AppSessionComparisonState?) async -> Bool {
        guard let peerID = comparison?.peerWorkoutID,
              workout(id: peerID) != nil,
              comparisonViewModel.canCompare(peerID) else {
            comparisonViewModel.clearComparison()
            workspaceMode = .workout
            return true
        }
        let modeBefore = workspaceMode
        let primaryID = selectedWorkout?.id
        let peer = await host?.loadWorkout(id: peerID)
        // A command accepted while the run was read is newer than the saved
        // session: it keeps its workspace.
        guard workspaceMode == modeBefore, selectedWorkout?.id == primaryID else {
            return true
        }
        guard let peer else {
            comparisonViewModel.clearComparison()
            workspaceMode = .workout
            return false
        }
        workspaceMode = .comparison
        comparisonViewModel.restorePair(with: peer, from: comparison)
        return true
    }

    /// Re-derive the visible library-level workspace after the library changed.
    func refreshLibraryWorkspace() {
        switch workspaceMode {
        case .personalHeatmap:
            personalHeatmap.refresh(workouts: workouts)
        case .trends:
            refreshTrends()
        case .personalRecords:
            personalRecords.refreshPersonalRecords()
        case .routeGroups:
            routeGroupsViewModel.refreshRouteGroups()
        case .workout, .comparison, .workoutLibrary:
            break
        }
    }

    /// Handle a window-wide command that may arrive without a focused scene.
    func handleWorkspaceCommand(_ command: AppWorkspaceCommand) {
        switch command {
        case .showPersonalHeatmap:
            showPersonalHeatmap()
        case .showTrends:
            showTrends()
        case .showPersonalRecords:
            showPersonalRecords()
        case .showRouteGroups:
            showRouteGroups()
        case .showAllRuns:
            showWorkoutLibrary(restoreManualQuery: true)
        }
    }

    /// Open the All Runs library workspace. Does not clear selected workout.
    ///
    /// When `restoreManualQuery` is true and a smart collection is active, the
    /// session manual query is restored once. Re-selecting All Runs while already
    /// in the manual context must not re-apply a stale snapshot over live edits.
    func showWorkoutLibrary(restoreManualQuery: Bool = false) {
        cancelActiveWorkspaceWork()
        comparisonViewModel.resetPair()
        workspaceMode = .workoutLibrary
        if restoreManualQuery, case .smartCollection = workoutLibrary.queryContext {
            workoutLibrary.returnToManualQuery(clearSnapshot: true)
        }
        // Ensure the library index tracks the current in-memory library.
        syncLibraryIndex()
        requestSessionSave()
    }

    /// Open All Runs under a smart collection.
    func showSmartCollection(id: UUID) {
        cancelActiveWorkspaceWork()
        comparisonViewModel.resetPair()
        workspaceMode = .workoutLibrary
        syncLibraryIndex()
        workoutLibrary.openSmartCollection(id: id)
        requestSessionSave()
    }

    /// Open All Runs with the favourites-only filter applied.
    func showAllFavoritesInLibrary() {
        showWorkoutLibrary(restoreManualQuery: true)
        workoutLibrary.showAllFavorites()
        requestSessionSave()
    }

    /// Open a workout from All Runs (enters `.workout`).
    func openWorkoutFromLibrary(_ workout: WorkoutSummary) {
        openWorkout(id: workout.id)
    }

    /// Cancel the background work owned by the workspace being left.
    ///
    /// Every workspace transition routes through here rather than testing for
    /// each workspace at each call site: only the current workspace can have
    /// work in flight, so one switch covers them all and the next workspace
    /// added needs one case, not a guard at every transition.
    func cancelActiveWorkspaceWork() {
        host?.cancelOpening()
        switch workspaceMode {
        case .personalHeatmap:
            personalHeatmap.cancel()
        case .trends:
            trends.cancel()
        case .personalRecords:
            personalRecords.cancel()
        case .routeGroups:
            routeGroupsViewModel.cancelRouteGroupRecluster()
        case .workout, .comparison, .workoutLibrary:
            break
        }
    }

    /// Open the Personal Heatmap workspace. Does not change selected workout.
    func showPersonalHeatmap() {
        cancelActiveWorkspaceWork()
        // Leave comparison / All Runs cleanly; workspaces are mutually exclusive.
        comparisonViewModel.resetPair()
        workspaceMode = .personalHeatmap
        personalHeatmap.refresh(workouts: workouts)
        requestSessionSave()
    }

    /// Open the Trends workspace. Does not change selected workout.
    ///
    /// When All Runs currently shows a smart collection and Trends is still on
    /// the entire-library default, the scope preselects that collection so
    /// trends respect the active filter.
    func showTrends() {
        cancelActiveWorkspaceWork()
        if !trends.hasBeenOpened,
           case .entireLibrary = trends.scope,
           case .smartCollection(let id, _) = workoutLibrary.queryContext {
            trends.scope = .smartCollection(id)
        }
        trends.markOpened()
        // Leave comparison / All Runs cleanly; workspaces are mutually exclusive.
        comparisonViewModel.resetPair()
        workspaceMode = .trends
        refreshTrends()
        trainingLoad.startTrainingLoadBackfillIfNeeded()
        requestSessionSave()
    }

    /// Gather current library/query state and re-aggregate Trends.
    func refreshTrends() {
        trends.refresh(inputs: TrendsRefreshInputs(
            workouts: workouts,
            entries: workoutLibrary.entries,
            documents: workoutLibrary.searchDocuments,
            smartCollections: libraryOrganization.smartCollections,
            currentQuery: workoutLibrary.currentRuntimeQuery()
        ))
    }

    /// Open the Routes workspace. Does not change selected workout.
    func showRouteGroups() {
        cancelActiveWorkspaceWork()
        comparisonViewModel.resetPair()
        workspaceMode = .routeGroups
        routeGroupsViewModel.refreshRouteGroups()
        routeGroupsViewModel.startRouteGroupBackfillIfNeeded()
        requestSessionSave()
    }

    /// Open the Personal Records workspace. Does not change selected workout.
    ///
    /// The first open may preselect the active smart collection; see
    /// `PersonalRecordsViewModel.prepareForOpen()`.
    func showPersonalRecords() {
        cancelActiveWorkspaceWork()
        personalRecords.prepareForOpen()
        comparisonViewModel.resetPair()
        workspaceMode = .personalRecords
        personalRecords.refreshPersonalRecords()
        personalRecords.startPersonalRecordsBackfillIfNeeded()
        requestSessionSave()
    }

    /// Open the workout behind one record effort, seek the replay position to
    /// the window start, and highlight the window range on the map and charts.
    /// Whole-run records (longest run, biggest ascent) open the workout
    /// without a range highlight.
    func openPersonalRecord(_ effort: PersonalRecordEffort) {
        guard workout(id: effort.workoutID) != nil else {
            return
        }
        openWorkout(id: effort.workoutID) { [weak self] in
            guard let self else { return }
            host?.highlightedWorkoutRange = effort.window.map {
                HighlightedWorkoutRange(
                    workoutID: effort.workoutID,
                    startDistanceMeters: $0.startDistanceMeters,
                    endDistanceMeters: $0.endDistanceMeters
                )
            }
            host?.workoutDetailTabRaw = "Overview"
            if let window = effort.window {
                replayController.seekToDistance(window.startDistanceMeters)
            }
        }
    }

    /// Navigate from a Trends period to All Runs filtered to that period.
    ///
    /// The filter uses the period bounds in the system zone; a run recorded
    /// abroad near a period boundary can therefore contribute to a bar whose
    /// filter excludes it (and vice versa) — an accepted display edge for
    /// mixed-zone libraries. Manual search/tag filters are preserved; an
    /// active smart collection becomes Modified through the normal path.
    func showWorkoutsInTrendsPeriod(_ key: WorkoutTrendsPeriodKey) {
        cancelActiveWorkspaceWork()
        comparisonViewModel.resetPair()
        workspaceMode = .workoutLibrary
        syncLibraryIndex()
        let bounds = WorkoutTrendsAggregator.periodBounds(
            for: key,
            timeZone: .current,
            weekConvention: trends.weekConvention
        )
        workoutLibrary.applyTrendsPeriodFilter(start: bounds.start, end: bounds.end)
        requestSessionSave()
    }

    func enterComparisonWorkspace() {
        cancelActiveWorkspaceWork()
        workspaceMode = .comparison
        requestSessionSave()
    }
}
