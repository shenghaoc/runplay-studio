import Foundation
import RunPlayCore

/// What library loading needs from the application state.
@MainActor
protocol WorkoutLibraryLoadHost: AnyObject {
    var workouts: [WorkoutSummary] { get set }
    var libraryWorkoutIDs: Set<UUID> { get set }
    var hasPersistedLibrary: Bool { get set }
    /// Set when a manifest read failed and demos are shown instead; cleared
    /// as soon as a real library loads.
    var libraryLoadFailed: Bool { get set }
    var unloadableWorkoutIDs: Set<UUID> { get set }
    var detectedSegments: [SegmentHighlight] { get set }
    var workspaceMode: AppWorkspaceMode { get }
    var errorMessage: String? { get }
    func workoutIndex(id: UUID) -> Int?
    func selectWorkout(_ workout: RunWorkout?, persistSelection: Bool)
    /// Load a workout and select it; returns when that is done.
    func openWorkoutAndWait(id: UUID, persistSelection: Bool) async
    func bumpPersonalRecordsLibraryRevision()
    @discardableResult
    func syncLibraryIndex() -> WorkoutLibraryOrganizationSnapshot
    func presentError(_ message: String)
}

/// Puts a loaded, imported or reloaded library into memory: the workouts,
/// their organization, the library index and the selection, or the bundled
/// demos when no persisted library exists.
@MainActor
final class WorkoutLibraryLoadModel {
    weak var host: (any WorkoutLibraryLoadHost)?

    /// The store actor for persistence. Nil only in tests without persistence.
    private let storeActor: WorkoutLibraryStoreActor?
    private let workoutDetails: WorkoutDetailLoader
    private let analysisContexts: WorkoutAnalysisContextCache
    private let libraryOrganization: LibraryOrganizationModel
    private let routeGroupsViewModel: RouteGroupsViewModel
    private let personalHeatmap: PersonalHeatmapViewModel
    private let personalRecords: PersonalRecordsViewModel
    private let workoutLibrary: WorkoutLibraryViewModel
    private let navigation: WorkspaceNavigationModel

    init(
        storeActor: WorkoutLibraryStoreActor?,
        workoutDetails: WorkoutDetailLoader,
        analysisContexts: WorkoutAnalysisContextCache,
        libraryOrganization: LibraryOrganizationModel,
        routeGroupsViewModel: RouteGroupsViewModel,
        personalHeatmap: PersonalHeatmapViewModel,
        personalRecords: PersonalRecordsViewModel,
        workoutLibrary: WorkoutLibraryViewModel,
        navigation: WorkspaceNavigationModel
    ) {
        self.storeActor = storeActor
        self.workoutDetails = workoutDetails
        self.analysisContexts = analysisContexts
        self.libraryOrganization = libraryOrganization
        self.routeGroupsViewModel = routeGroupsViewModel
        self.personalHeatmap = personalHeatmap
        self.personalRecords = personalRecords
        self.workoutLibrary = workoutLibrary
        self.navigation = navigation
    }

    private var workouts: [WorkoutSummary] {
        get { host?.workouts ?? [] }
        set { host?.workouts = newValue }
    }

    private var libraryWorkoutIDs: Set<UUID> {
        get { host?.libraryWorkoutIDs ?? [] }
        set { host?.libraryWorkoutIDs = newValue }
    }

    private var hasPersistedLibrary: Bool {
        get { host?.hasPersistedLibrary ?? false }
        set { host?.hasPersistedLibrary = newValue }
    }

    private var detectedSegments: [SegmentHighlight] {
        get { host?.detectedSegments ?? [] }
        set { host?.detectedSegments = newValue }
    }

    private func workoutIndex(id: UUID) -> Int? {
        host?.workoutIndex(id: id)
    }

    private func selectWorkout(_ workout: RunWorkout?, persistSelection: Bool) {
        host?.selectWorkout(workout, persistSelection: persistSelection)
    }

    private func openWorkout(id: UUID) async {
        await host?.openWorkoutAndWait(id: id, persistSelection: false)
    }

    private func bumpPersonalRecordsLibraryRevision() {
        host?.bumpPersonalRecordsLibraryRevision()
    }

    private func syncLibraryIndex() {
        host?.syncLibraryIndex()
    }

    func applyLibraryLoadResult(_ result: WorkoutLibraryLoadResult) async {
        switch result {
        case .demos(let loadErrorMessage, let organization, let manifestPresent):
            host?.libraryLoadFailed = loadErrorMessage != nil && !manifestPresent
            host?.unloadableWorkoutIDs = Set(organization.unloadableWorkoutIDs)
            analysisContexts.removeAll()
            workouts = []
            libraryOrganization.favoriteWorkoutIDs = []
            libraryOrganization.tags = organization.tags
            libraryOrganization.smartCollections = organization.smartCollections
            routeGroupsViewModel.routeGroups = organization.routeGroups
            routeGroupsViewModel.routeGroupAssignments = organization.routeGroupAssignments
            libraryWorkoutIDs = []
            // Empty persisted libraries still own organisation (and future imports).
            hasPersistedLibrary = manifestPresent
            loadSampleWorkouts(resetOrganization: false)
            if let message = workoutStorageWarning(loadErrorMessage, organization: organization) {
                host?.presentError(message)
            }
        case .workouts(let loaded, let selectedWorkoutID, let favoriteIDs, let organization, let warning):
            await adoptLoadedLibrary(
                loaded,
                selectedID: selectedWorkoutID,
                favoriteIDs: favoriteIDs,
                organization: organization
            )
            if let message = workoutStorageWarning(warning, organization: organization) {
                host?.presentError(message)
            }
        }
    }

    /// Replace the in-memory library with a persisted load result and
    /// select its stored selection (or the first workout).
    func adoptLoadedLibrary(
        _ loaded: [WorkoutSummary],
        selectedID: UUID?,
        favoriteIDs: Set<UUID>,
        organization: WorkoutLibraryOrganizationSnapshot
    ) async {
        host?.libraryLoadFailed = false
        host?.unloadableWorkoutIDs = Set(organization.unloadableWorkoutIDs)
        analysisContexts.removeAll()
        workoutDetails.forgetAll()
        workouts = loaded
        libraryOrganization.favoriteWorkoutIDs = favoriteIDs
        libraryOrganization.tags = organization.tags
        libraryOrganization.smartCollections = organization.smartCollections
        routeGroupsViewModel.routeGroups = organization.routeGroups
        routeGroupsViewModel.routeGroupAssignments = organization.routeGroupAssignments
        personalHeatmap.applyOrganization(organization)
        libraryWorkoutIDs = Set(loaded.map(\.id))
        hasPersistedLibrary = true
        bumpPersonalRecordsLibraryRevision()
        workoutLibrary.replaceLibrary(
            workouts: loaded,
            favoriteIDs: favoriteIDs,
            organization: organization
        )
        let selected = selectedID.flatMap { id in loaded.first(where: { $0.id == id }) }
            ?? loaded.first
        if let selected {
            await openWorkout(id: selected.id)
        } else {
            selectWorkout(nil, persistSelection: false)
        }
    }

    func workoutStorageWarning(_ diagnostic: String?, organization: WorkoutLibraryOrganizationSnapshot) -> String? {
        guard !organization.unloadableWorkoutIDs.isEmpty else { return diagnostic }
        let notice = studioLocalized("This build cannot load some workouts. Their files and library entries were preserved.")
        let ids = organization.unloadableWorkoutIDs.map(\.uuidString).joined(separator: "\n")
        return [notice, ids, diagnostic].compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Load bundled demo workouts.
    ///
    /// - Parameter resetOrganization: When true (default), clear tags/collections and
    ///   mark the library as non-persisted. Empty-library loads keep organisation.
    func loadSampleWorkouts(resetOrganization: Bool = true) {
        let demos = BundledDemoWorkouts.load()
        workoutDetails.keepUnsaved(demos)
        workouts.append(contentsOf: demos.map(WorkoutSummary.init))
        if let lastDemo = demos.last {
            // Use persisted segments from the analyzed workout.
            detectedSegments = lastDemo.segments
        }

        libraryOrganization.favoriteWorkoutIDs = []
        libraryWorkoutIDs = []
        if resetOrganization {
            libraryOrganization.tags = []
            libraryOrganization.smartCollections = []
            hasPersistedLibrary = false
            workoutLibrary.replaceLibrary(workouts: workouts, favoriteIDs: [], organization: .empty)
        } else {
            // Demos are browsable only; keep persisted tags/collections for management.
            workoutLibrary.replaceLibrary(
                workouts: workouts,
                favoriteIDs: [],
                organization: WorkoutLibraryOrganizationSnapshot(
                    tags: libraryOrganization.tags,
                    tagAssignments: [],
                    smartCollections: libraryOrganization.smartCollections
                )
            )
        }

        if let firstDemo = demos.first {
            selectWorkout(firstDemo, persistSelection: false)
        } else if host?.errorMessage == nil {
            host?.presentError(studioLocalized("Bundled demo workouts are unavailable. You can still import a GPX, TCX, FIT, or JSON file."))
        }
    }

    /// Adds or replaces the imported workout in memory. The first successful
    /// import after demos drops the non-persisted demos so favourites and
    /// metadata cannot target IDs missing from the manifest.
    func adoptImportedWorkout(_ workout: RunWorkout) {
        let summary = WorkoutSummary(workout)
        defer { workoutDetails.workoutDidChange(workout) }
        // First successful import after demos: drop non-persisted demos so
        // favourites/metadata cannot target IDs missing from the manifest.
        if !hasPersistedLibrary || libraryWorkoutIDs.isEmpty {
            analysisContexts.removeAll()
            workoutDetails.forgetAll()
            workouts = [summary]
            libraryWorkoutIDs = [workout.id]
        } else if let existingIndex = workoutIndex(id: workout.id) {
            workouts[existingIndex] = summary
            libraryWorkoutIDs.insert(workout.id)
        } else {
            workouts.append(summary)
            libraryWorkoutIDs.insert(workout.id)
        }
    }

    func adoptCommittedImport(_ workout: RunWorkout) {
        analysisContexts.remove(workout.id)
        adoptImportedWorkout(workout)
        hasPersistedLibrary = true
        host?.libraryLoadFailed = false
        bumpPersonalRecordsLibraryRevision()
        syncLibraryIndex()
        routeGroupsViewModel.startRouteGroupAssignment(for: [workout.id])
    }

    /// Reload the authoritative post-commit library state.
    ///
    /// Shared by the archive and FIT batch flows so both surface exactly the
    /// same library, selection, and heatmap behaviour after a commit.
    func reloadLibraryAfterBatchCommit(onLoadFailure: (String) -> Void) async {
        guard let storeActor else { return }
        let signpost = Signposts.library.beginInterval("loadLibrary")
        let result = await storeActor.loadLibrary()
        Signposts.library.endInterval("loadLibrary", signpost)
        switch result {
        case .workouts(let loaded, let selectedID, let favoriteIDs, let organization, let warning):
            await adoptLoadedLibrary(
                loaded,
                selectedID: selectedID,
                favoriteIDs: favoriteIDs,
                organization: organization
            )
            navigation.refreshLibraryWorkspace()
            if host?.workspaceMode == .personalRecords {
                personalRecords.startPersonalRecordsBackfillIfNeeded()
            }
            // Assign the whole committed batch asynchronously, exactly like
            // the single-import path: durable first, grouped shortly after.
            // The pass skips workouts that already carry records, so only
            // the newly committed runs are matched.
            routeGroupsViewModel.startRouteGroupAssignment(for: Array(libraryWorkoutIDs))
            if !organization.unloadableWorkoutIDs.isEmpty,
               let message = workoutStorageWarning(warning, organization: organization) {
                onLoadFailure(message)
            }
        case .demos(let message, let organization, let manifestPresent):
            // Unexpected after a successful commit; fall back without wiping
            // user organisation.
            host?.libraryLoadFailed = message != nil && !manifestPresent
            libraryOrganization.tags = organization.tags
            libraryOrganization.smartCollections = organization.smartCollections
            hasPersistedLibrary = manifestPresent
            if let warning = workoutStorageWarning(message, organization: organization) {
                onLoadFailure(warning)
            }
        }
    }
}
