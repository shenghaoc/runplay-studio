import Combine
import Foundation
import RunPlayCore
import RunPlayPlatform
import SwiftUI

import UniformTypeIdentifiers

/// Main application state manager.
@MainActor
class AppState: ObservableObject {
    @Published var workouts: [WorkoutSummary] = []
    /// The open workout, with its route.
    @Published var selectedWorkout: RunWorkout?
    /// The workout being loaded to become `selectedWorkout`.
    @Published private(set) var openingWorkoutID: UUID?
    @Published var showImporter = false
    @Published var showArchiveImporter = false
    /// Whether the Apple Health export file picker is on screen.
    @Published var showAppleHealthImporter = false
    @Published var errorMessage: String?
    @Published var showingError = false
    @Published var detectedSegments: [SegmentHighlight] = []
    @Published var selectedSegment: SegmentHighlight?

    /// A distance range highlighted on the workout map and charts, set by
    /// Personal Records navigation. Transient: cleared when another workout is
    /// selected; never persisted in the session.
    @Published var highlightedWorkoutRange: HighlightedWorkoutRange?

    /// Increments whenever the in-memory library's record windows change
    /// (load, import, delete, backfill update), so derived UI such as the
    /// workout Overview badges can recompute without walking the library on
    /// replay ticks.
    @Published private(set) var personalRecordsLibraryRevision = 0

    func bumpPersonalRecordsLibraryRevision() {
        personalRecordsLibraryRevision += 1
    }

    @Published var operationState: LibraryOperationState = .idle

    /// Requests the All Runs view to present the collection manager. This is
    /// shared workspace state so a sidebar action survives the destination
    /// transition instead of relying on a notification that a new view may
    /// not yet be observing.
    @Published var showSmartCollectionsManager = false

    /// True when the in-memory library is backed by a persisted manifest.
    /// Bundled demos leave this false so favourite/metadata actions stay disabled.
    @Published var hasPersistedLibrary = false

    /// IDs known to exist in the persisted library manifest.
    /// Bundled demos are never added here, even if still shown in-session.
    @Published var libraryWorkoutIDs: Set<UUID> = []

    /// Single source of truth for which workspace is visible. Changed by
    /// `navigation` and the comparison model, never directly by a view.
    @Published var workspaceMode: AppWorkspaceMode = .workout

    /// Durable presentation values owned by the application rather than a
    /// recreated detail view.
    @Published var workoutDetailTabRaw = "Overview" {
        didSet { requestSessionSave() }
    }
    @Published var workoutMapDisplayModeRaw = "2D" {
        didSet { requestSessionSave() }
    }
    @Published var sidebarVisibilityRaw = "automatic" {
        didSet { requestSessionSave() }
    }

    /// Set by RunPlayStudioApp after both application-owned objects exist.
    /// AppSessionController's back-reference to AppState is weak, so this
    /// forward link does not create a retain cycle.
    var sessionController: AppSessionController?

    /// Owns the compared workout, alignment mode, Route-Aware DTW load
    /// state, cache, and mapping.
    let comparisonViewModel: ComparisonViewModel

    /// Compatibility view of comparison mode. Prefer `workspaceMode`.
    var isComparing: Bool {
        get { workspaceMode == .comparison }
        set {
            if newValue {
                navigation.enterComparisonWorkspace()
            } else if workspaceMode == .comparison {
                comparisonViewModel.clearComparison()
            }
        }
    }

    /// Rebuild the library index from the in-memory workouts, favourites
    /// and organization. Returns the organization it applied.
    @discardableResult
    func syncLibraryIndex() -> WorkoutLibraryOrganizationSnapshot {
        let organization = currentOrganizationSnapshot()
        workoutLibrary.replaceLibrary(
            workouts: workouts,
            favoriteIDs: libraryOrganization.favoriteWorkoutIDs,
            organization: organization
        )
        return organization
    }

    /// Show an application error alert.
    func presentError(_ message: String) {
        errorMessage = message
        showingError = true
    }

    /// The in-memory workout with this id, if the collection holds it.
    func workout(id: UUID) -> WorkoutSummary? {
        workouts.first { $0.id == id }
    }

    /// Where the workout with this id sits in `workouts`, for in-place updates.
    func workoutIndex(id: UUID) -> Int? {
        workouts.firstIndex { $0.id == id }
    }

    let replayController = ReplayController()
    let comparisonService = WorkoutComparisonService()
    let personalHeatmap: PersonalHeatmapViewModel
    let trends: TrendsViewModel
    let personalRecords: PersonalRecordsViewModel
    /// Owns the athlete profile and the training-load passes.
    let trainingLoad: TrainingLoadModel
    let routeGroupsViewModel: RouteGroupsViewModel
    let workoutLibrary: WorkoutLibraryViewModel
    /// Owns favourites, tags, smart collections and workout details.
    let libraryOrganization: LibraryOrganizationModel
    /// Moves between the workout, comparison and library-level workspaces.
    let navigation: WorkspaceNavigationModel
    /// Puts loaded, imported and reloaded libraries into memory.
    let libraryLoader: WorkoutLibraryLoadModel
    /// Owns the DEM tile folder and elevation corrections.
    let elevationCorrection: ElevationCorrectionModel

    /// Loads the route of a workout that a view opens.
    let workoutDetails: WorkoutDetailLoader

    /// Main-actor-owned immutable contexts avoid rebuilding 100k-point
    /// elevation profiles from multiple SwiftUI computed properties.
    let analysisContexts = WorkoutAnalysisContextCache()

    /// True when an application-owned modal presentation is on screen.
    ///
    /// Background replay, delete, and import commands stay inert while this is
    /// true. `ContentView` combines it with its own view-local presentations.
    var isModalPresentationActive: Bool {
        imports.isPresentingImportSession
            || showImporter
            || showArchiveImporter
            || showAppleHealthImporter
            || showSmartCollectionsManager
            || showingError
    }

    /// The store actor for persistence. Nil only in tests without persistence.
    let storeActor: WorkoutLibraryStoreActor?

    /// Owns single-file, watch-folder and batch imports with their sheets.
    let imports: WorkoutImportModel
    /// Deletes workouts from the persisted library.
    let deletion: WorkoutDeletionModel

    /// Retained, injectable policy shared by app-owned transition models.
    let announcementPolicy: AccessibilityAnnouncementPolicy

    /// The load behind `openingWorkoutID`.
    private var openingTask: Task<Void, Never>?
    /// Handle for the current selection persistence task.
    private var selectionTask: Task<Void, Never>?

    /// Create AppState with injectable services.
    ///
    /// This initializer does **not** launch background tasks. Call `start()` to
    /// load the persisted library asynchronously.
    ///
    /// - Parameters:
    ///   - storeActor: The persistence actor. Pass `nil` to skip persistence (tests only).
    ///   - importService: The import service. Pass `nil` to skip import (tests only).
    init(
        storeActor: WorkoutLibraryStoreActor? = nil,
        importService: WorkoutImportServicing? = nil,
        archiveService: (any WorkoutArchiveScanning & WorkoutArchiveImporting)? = nil,
        fitSessionService: (any FITFileScanning & FITSessionBatchImporting)? = nil,
        appleHealthArchiveService: AppleHealthArchiveService? = nil,
        profileStore: (any AthleteProfileStoring)? = nil,
        demSettingsStore: (any DEMTileSettingsStoring)? = nil,
        accessibilityAnnouncer: any AccessibilityAnnouncing
    ) {
        let announcementPolicy = AccessibilityAnnouncementPolicy(
            announcer: accessibilityAnnouncer
        )
        self.storeActor = storeActor
        let workoutDetails = WorkoutDetailLoader(store: storeActor)
        self.workoutDetails = workoutDetails
        self.elevationCorrection = ElevationCorrectionModel(
            store: storeActor,
            settingsStore: demSettingsStore,
            announcementPolicy: announcementPolicy
        )
        self.announcementPolicy = announcementPolicy
        self.personalHeatmap = PersonalHeatmapViewModel(
            workoutDetails: workoutDetails,
            announcementPolicy: announcementPolicy
        )
        let trends = TrendsViewModel(
            announcementPolicy: announcementPolicy
        )
        self.trends = trends
        self.trainingLoad = TrainingLoadModel(
            store: storeActor,
            profileStore: profileStore,
            trends: trends
        )
        self.personalRecords = PersonalRecordsViewModel(
            backfillStore: storeActor,
            announcementPolicy: announcementPolicy
        )
        let workoutLibrary = WorkoutLibraryViewModel(
            announcementPolicy: announcementPolicy
        )
        self.workoutLibrary = workoutLibrary
        self.libraryOrganization = LibraryOrganizationModel(
            store: storeActor,
            workoutLibrary: workoutLibrary,
            announcementPolicy: announcementPolicy
        )
        self.deletion = WorkoutDeletionModel(store: storeActor)
        self.imports = WorkoutImportModel(
            storeActor: storeActor,
            importService: importService,
            archiveService: archiveService,
            fitSessionService: fitSessionService,
            appleHealthArchiveService: appleHealthArchiveService,
            announcementPolicy: announcementPolicy,
            trainingLoad: trainingLoad,
            elevationCorrection: elevationCorrection,
            libraryOrganization: libraryOrganization
        )
        let comparisonViewModel = ComparisonViewModel(
            announcementPolicy: announcementPolicy
        )
        self.comparisonViewModel = comparisonViewModel
        self.routeGroupsViewModel = RouteGroupsViewModel(store: storeActor, workoutDetails: workoutDetails)
        self.navigation = WorkspaceNavigationModel(
            comparisonViewModel: comparisonViewModel,
            personalHeatmap: personalHeatmap,
            trends: trends,
            personalRecords: personalRecords,
            trainingLoad: trainingLoad,
            routeGroupsViewModel: routeGroupsViewModel,
            workoutLibrary: workoutLibrary,
            libraryOrganization: libraryOrganization,
            replayController: replayController
        )
        self.libraryLoader = WorkoutLibraryLoadModel(
            storeActor: storeActor,
            workoutDetails: workoutDetails,
            analysisContexts: analysisContexts,
            libraryOrganization: libraryOrganization,
            routeGroupsViewModel: routeGroupsViewModel,
            personalHeatmap: personalHeatmap,
            personalRecords: personalRecords,
            workoutLibrary: workoutLibrary,
            navigation: navigation
        )
        let displayedWorkoutIDs: @MainActor () -> Set<UUID> = { [weak self] in
            Set([self?.selectedWorkout?.id, self?.comparisonViewModel.comparisonWorkout?.id].compactMap { $0 })
        }
        workoutDetails.displayedWorkoutIDs = displayedWorkoutIDs
        analysisContexts.displayedWorkoutIDs = displayedWorkoutIDs
        navigation.host = self
        libraryLoader.host = self
        comparisonViewModel.host = self
        routeGroupsViewModel.host = self
        personalRecords.host = self
        trainingLoad.host = self
        libraryOrganization.host = self
        elevationCorrection.host = self
        imports.host = self
    }

    /// Convenience init for production: creates real services rooted at the given directory.
    convenience init(libraryRoot: URL, accessibilityAnnouncer: any AccessibilityAnnouncing) {
        let store = FileWorkoutLibraryStore(rootURL: libraryRoot)
        let actor = WorkoutLibraryStoreActor(store: store)
        let importService = WorkoutImportService()
        let archiveService = StravaArchiveService()
        let fitSessionService = FITSessionImportService(digest: CryptoKitContentDigest())
        self.init(
            storeActor: actor,
            importService: importService,
            archiveService: archiveService,
            fitSessionService: fitSessionService,
            appleHealthArchiveService: AppleHealthArchiveService(),
            profileStore: FileAthleteProfileStore(rootURL: libraryRoot),
            demSettingsStore: FileDEMTileSettingsStore(rootURL: libraryRoot),
            accessibilityAnnouncer: accessibilityAnnouncer
        )
        imports.attachWatchFolderCoordinator(
            store: FileWatchFolderStore(rootURL: libraryRoot),
            digest: CryptoKitContentDigest()
        )
    }

    deinit {
        openingTask?.cancel()
        selectionTask?.cancel()
    }

    // MARK: - Application session

    func requestSessionSave(replay: Bool = false) {
        sessionController?.requestSave(replay: replay)
    }

    /// Build a logical snapshot from current application/workspace state.
    /// Library membership and selected-workout authority remain in the
    /// manifest; replay stores only a validated ID and scalar position.
    func makeSessionSnapshot() -> AppSessionSnapshot {
        let replay: AppSessionReplayState? = selectedWorkout.map {
            AppSessionReplayState(
                workoutID: $0.id,
                elapsedSeconds: replayController.state.currentTime,
                playbackSpeed: replayController.state.playbackSpeed
            )
        }
        return AppSessionSnapshot(
            destination: navigation.sessionDestination(),
            sidebarVisibilityRaw: sidebarVisibilityRaw,
            workout: AppSessionWorkoutState(
                tabRaw: workoutDetailTabRaw,
                mapDisplayModeRaw: workoutMapDisplayModeRaw
            ),
            library: workoutLibrary.sessionState(),
            heatmap: personalHeatmap.sessionState(),
            trends: trends.sessionState(),
            personalRecords: personalRecords.sessionState(),
            // Persist a comparison only in comparison mode.
            comparison: workspaceMode == .comparison ? comparisonViewModel.sessionState() : nil,
            replay: replay
        )
    }

    /// Lightweight facts used to validate persisted references before apply.
    func sessionValidationContext() -> AppSessionValidationContext {
        AppSessionValidationContext(
            workoutIDs: Set(workouts.map(\.id)),
            selectedWorkoutID: selectedWorkout?.id,
            smartCollectionIDs: Set(libraryOrganization.smartCollections.map(\.id)),
            tagIDs: Set(libraryOrganization.tags.map(\.id)),
            routeGroupIDs: Set(routeGroupsViewModel.routeGroups.map(\.id)),
            replayDuration: replayController.state.totalDuration.isFinite
                ? replayController.state.totalDuration
                : selectedWorkout?.summary.totalElapsedSeconds,
            workoutDistanceMetersByID: Dictionary(
                uniqueKeysWithValues: workouts.map {
                    ($0.id, max(0, $0.summary.totalDistanceMeters))
                }
            )
        )
    }

    /// Apply validated session context after the manifest-selected workout is
    /// already published. This never changes selectedWorkout from disk.
    ///
    /// - Returns: False when a run of the session is in the library but could
    ///   not be read, so the session was not restored completely.
    @discardableResult
    func applySessionSnapshot(_ snapshot: AppSessionSnapshot) async -> Bool {
        workoutDetailTabRaw = snapshot.workout.tabRaw
        workoutMapDisplayModeRaw = snapshot.workout.mapDisplayModeRaw
        sidebarVisibilityRaw = snapshot.sidebarVisibilityRaw
        personalHeatmap.restoreSessionState(snapshot.heatmap)
        trends.restoreSessionState(snapshot.trends)
        personalRecords.restoreSessionState(snapshot.personalRecords)

        syncLibraryIndex()

        var collectionID: UUID?
        if case .smartCollection(let id) = snapshot.destination {
            collectionID = id
        }
        if snapshot.destination != .comparison {
            comparisonViewModel.clearComparison()
        }
        // Only a smart-collection destination restores an active collection.
        workoutLibrary.restoreSessionState(
            manualQuery: snapshot.library.manualQuery,
            activeSmartCollectionID: collectionID,
            activeSmartCollectionModified: collectionID != nil
                && snapshot.library.activeSmartCollectionModified,
            modifiedWorkingQuery: collectionID != nil ? snapshot.library.modifiedWorkingQuery : nil
        )
        let restored = await navigation.restoreWorkspace(snapshot.destination, comparison: snapshot.comparison)
        restoreReplay(snapshot.replay)
        return restored
    }

    /// Restores the persisted replay of the selected workout, or loads the
    /// selected workout paused at the start.
    private func restoreReplay(_ replay: AppSessionReplayState?) {
        if let selectedWorkout,
           let replay,
           replay.workoutID == selectedWorkout.id {
            replayController.restore(
                workout: selectedWorkout,
                elapsedSeconds: replay.elapsedSeconds,
                playbackSpeed: replay.playbackSpeed
            )
        } else if let selectedWorkout {
            replayController.load(selectedWorkout)
            replayController.pause()
        }
    }

    // MARK: - Startup

    /// Load the persisted library asynchronously.
    ///
    /// Call from `.task` on the root view. Sets `operationState` to
    /// `.loadingLibrary` while loading and `.idle` when complete.
    /// Always resets to `.idle` even if the task is cancelled.
    func start() async {
        elevationCorrection.openDEMTileFolder()
        guard let storeActor else {
            libraryLoader.loadSampleWorkouts()
            announcementPolicy.handle(.libraryLoaded(count: workouts.count))
            return
        }

        operationState = .loadingLibrary
        defer {
            operationState = .idle
            imports.startWatchFolders()
        }

        let signpost = Signposts.library.beginInterval("loadLibrary")
        let result = await storeActor.loadLibrary()
        Signposts.library.endInterval("loadLibrary", signpost)
        await libraryLoader.applyLibraryLoadResult(result)
        announcementPolicy.handle(.libraryLoaded(count: workouts.count))
    }

    // MARK: - Selection

    /// Open a library workout: load it, then select it.
    ///
    /// The previous selection stays on screen until the load ends, and
    /// `openingWorkoutID` names the workout meanwhile. Another selection or a
    /// workspace change cancels the load. A workout that cannot be read is
    /// reported and the selection stays.
    ///
    /// - Parameter then: Runs once the workout is selected.
    func openWorkout(
        id: UUID,
        persistSelection: Bool = true,
        then: (() -> Void)? = nil
    ) {
        if let workout = workoutDetails.workoutInMemory(id: id) {
            let signpost = Signposts.library.beginInterval(
                "openWorkout", id: Signposts.library.makeSignpostID(), "in memory"  // l10n-exempt: signpost message
            )
            selectWorkout(workout, persistSelection: persistSelection)
            then?()
            Signposts.library.endInterval("openWorkout", signpost)
            return
        }
        openingTask?.cancel()
        openingWorkoutID = id
        let signpost = Signposts.library.beginInterval(
            "openWorkout", id: Signposts.library.makeSignpostID(), "read"  // l10n-exempt: signpost message
        )
        openingTask = Task(name: "openWorkout") { [weak self] in
            defer { Signposts.library.endInterval("openWorkout", signpost) }
            let workout = await self?.loadWorkout(id: id)
            guard let self, !Task.isCancelled else { return }
            cancelOpening()
            if let workout {
                selectWorkout(workout, persistSelection: persistSelection)
                then?()
            }
        }
    }

    /// `openWorkout(id:)`, returning when the workout is selected.
    func openWorkoutAndWait(id: UUID, persistSelection: Bool) async {
        openWorkout(id: id, persistSelection: persistSelection)
        await openingTask?.value
    }

    /// Abandon the workout being opened; the selection stays.
    func cancelOpening() {
        openingTask?.cancel()
        openingTask = nil
        if openingWorkoutID != nil {
            openingWorkoutID = nil
        }
    }

    /// The workout with its route. A failure is reported, except when the
    /// calling task was cancelled.
    func loadWorkout(id: UUID) async -> RunWorkout? {
        do {
            return try await workoutDetails.workout(id: id)
        } catch {
            if !Task.isCancelled {
                presentError(studioLocalized("The run could not be opened: \(error.localizedDescription)"))
            }
            return nil
        }
    }

    /// Select a loaded workout for viewing.
    ///
    /// Selecting a workout exits heatmap and, when the selected workout is the
    /// comparison peer, clears comparison. Selection persistence is unchanged.
    ///
    /// UI state updates immediately. If `persistSelection` is true, the
    /// manifest write is asynchronous with last-write-wins semantics.
    func selectWorkout(_ workout: RunWorkout?, persistSelection: Bool = true) {
        cancelOpening()
        if workout?.id != selectedWorkout?.id {
            // A run being read for comparison was asked for with the previous
            // selection.
            comparisonViewModel.cancelOpening()
        }
        selectedWorkout = workout
        selectedSegment = nil
        if workout?.id != highlightedWorkoutRange?.workoutID {
            highlightedWorkoutRange = nil
        }
        switch workspaceMode {
        case .personalHeatmap, .trends, .personalRecords, .routeGroups, .workoutLibrary:
            navigation.cancelActiveWorkspaceWork()
            workspaceMode = .workout
        case .workout, .comparison:
            break
        }
        if let workout, comparisonViewModel.comparisonWorkout?.id == workout.id {
            comparisonViewModel.clearComparison()
        } else if workspaceMode == .comparison, workout == nil {
            comparisonViewModel.clearComparison()
        }
        if let workout = workout {
            replayController.load(workout)
            // Use persisted segments instead of recomputing.
            detectedSegments = workout.segments
        } else {
            detectedSegments = []
        }

        if persistSelection, let storeActor {
            let id = workout?.id
            selectionTask?.cancel()
            selectionTask = Task { [weak self] in
                do {
                    try await storeActor.setSelectedWorkoutID(id)
                    self?.requestSessionSave()
                } catch is CancellationError {
                    // A newer selection superseded this one.
                } catch {
                    self?.errorMessage = studioLocalized("Selection changed, but could not be saved: \(error.localizedDescription)")
                    self?.showingError = true
                }
            }
        } else if persistSelection {
            requestSessionSave()
        }
    }

    // MARK: - Deletion

    /// Delete a workout.
    ///
    /// The manifest transaction runs off the main actor. UI state updates
    /// only after the logical deletion commits.
    func deleteWorkout(id: UUID) async {
        guard operationState == .idle else { return }
        cancelOpenings(of: id)

        // Cancel pending selection persistence to prevent a stale write
        // from saving the deleted workout as selected after removal.
        selectionTask?.cancel()

        if deletion.persists {
            operationState = .deleting(workoutID: id)
        }
        // The next selection is read before the deletion commits, so the
        // manifest never names a run that cannot be shown, and the deleted
        // workout gives way to it and not to an empty workspace.
        var successor: RunWorkout?
        if selectedWorkout?.id == id, let next = workouts.first(where: { $0.id != id }) {
            successor = await loadWorkout(id: next.id)
        }
        let newSelectedID = successor?.id
        let outcome = await deletion.delete(workoutID: id, newSelectedID: newSelectedID)
        switch outcome {
        case .deleted, .deletedWithWarning:
            // Always use the UI-level selection snapshot. With a warning the
            // manifest committed but the file is orphaned: remove and warn.
            // A read of the workout that began before the deletion must not
            // show it afterwards.
            cancelOpenings(of: id)
            workoutDetails.forget(id)
            workouts.removeAll { $0.id == id }
            libraryOrganization.favoriteWorkoutIDs.remove(id)
            libraryWorkoutIDs.remove(id)
            analysisContexts.remove(id)
            workoutLibrary.removeWorkout(id: id)
            applyDeletionSelection(
                deletingSelectedWorkout: selectedWorkout?.id == id,
                deletingComparisonWorkout: comparisonViewModel.comparisonWorkout?.id == id,
                successor: successor
            )
            if case .deletedWithWarning(let message) = outcome {
                presentError(message)
            }
        case .failed(let message):
            presentError(message)
        }
        if deletion.persists {
            operationState = .idle
        }
        bumpPersonalRecordsLibraryRevision()
        // The actor repaired route-group membership transactionally; mirror
        // the persisted organization so Routes and the route filter agree.
        Task { @MainActor in
            await self.routeGroupsViewModel.refreshRouteGroupOrganization()
        }
        requestSessionSave()
    }

    /// Abandons the workout when it is being read to become the selection or
    /// the compared run.
    private func cancelOpenings(of id: UUID) {
        if openingWorkoutID == id {
            cancelOpening()
        }
        if comparisonViewModel.openingWorkoutID == id {
            comparisonViewModel.cancelOpening()
        }
    }

    private func applyDeletionSelection(
        deletingSelectedWorkout: Bool,
        deletingComparisonWorkout: Bool,
        successor: RunWorkout?
    ) {
        // A library-level workspace stays visible across a deletion; the
        // workout workspace instead follows the selection.
        let libraryWorkspace: AppWorkspaceMode?
        switch workspaceMode {
        case .personalHeatmap, .trends, .personalRecords, .routeGroups, .workoutLibrary:
            libraryWorkspace = workspaceMode
        case .workout, .comparison:
            libraryWorkspace = nil
        }
        if deletingSelectedWorkout {
            comparisonViewModel.clearComparison()
            if let libraryWorkspace {
                selectedWorkout = successor
                selectedSegment = nil
                if let selectedWorkout {
                    replayController.load(selectedWorkout)
                    detectedSegments = selectedWorkout.segments
                } else {
                    detectedSegments = []
                }
                workspaceMode = libraryWorkspace
                navigation.refreshLibraryWorkspace()
            } else {
                selectWorkout(successor, persistSelection: false)
            }
        } else if deletingComparisonWorkout {
            comparisonViewModel.clearComparison()
            if let libraryWorkspace {
                workspaceMode = libraryWorkspace
                navigation.refreshLibraryWorkspace()
            }
        } else if libraryWorkspace != nil {
            navigation.refreshLibraryWorkspace()
        }
    }

    func currentOrganizationSnapshot() -> WorkoutLibraryOrganizationSnapshot {
        // Prefer live All Runs entry assignments so in-session tag edits stay
        // coherent across replaceLibrary without reloading the manifest.
        let assignments = workoutLibrary.entries.compactMap { entry -> WorkoutTagAssignment? in
            guard !entry.tagIDs.isEmpty else { return nil }
            return WorkoutTagAssignment(workoutID: entry.id, tagIDs: entry.tagIDs)
        }
        return WorkoutLibraryOrganizationSnapshot(
            tags: libraryOrganization.tags,
            tagAssignments: assignments,
            smartCollections: libraryOrganization.smartCollections,
            routeGroups: routeGroupsViewModel.routeGroups,
            routeGroupAssignments: routeGroupsViewModel.routeGroupAssignments
        )
    }

    func analysisContext(for workout: RunWorkout) -> WorkoutAnalysisContext {
        analysisContexts.context(for: workout)
    }

    /// Return an already-derived context without performing route-sized work.
    func cachedAnalysisContext(for workout: RunWorkout) -> WorkoutAnalysisContext? {
        analysisContexts.cachedContext(for: workout)
    }
}

extension AppState: ComparisonWorkspaceHost {
    var isComparisonWorkspaceActive: Bool {
        workspaceMode == .comparison
    }

    func workoutInMemory(id: UUID) -> RunWorkout? {
        workoutDetails.workoutInMemory(id: id)
    }

    func showComparisonWorkspace(_ shown: Bool) {
        workspaceMode = shown ? .comparison : .workout
    }

    func cancelActiveWorkspaceWork() {
        navigation.cancelActiveWorkspaceWork()
    }
}

extension AppState: WorkspaceNavigationHost {}

extension AppState: WorkoutLibraryLoadHost {}

extension AppState: RouteGroupsHost {
    func applyHeatmapOrganization(_ organization: WorkoutLibraryOrganizationSnapshot) {
        personalHeatmap.applyOrganization(organization)
    }

    func adoptSmartCollections(_ collections: [WorkoutSmartCollection]) {
        libraryOrganization.smartCollections = collections
    }

    func adoptRouteGroupMerge(sourceID: UUID, into targetID: UUID) {
        workoutLibrary.redirectMergedRouteGroup(sourceID: sourceID, into: targetID)
        personalHeatmap.redirectMergedRouteGroup(sourceID: sourceID, into: targetID)
        requestSessionSave()
    }

    func scheduleOrganizationRefresh() {
        workoutLibrary.applyOrganizationSnapshot(
            currentOrganizationSnapshot(),
            schedule: true
        )
        personalHeatmap.applyOrganization(currentOrganizationSnapshot())
    }

    func reportOrganizationEditError(_ message: String) {
        libraryOrganization.organizationEditError = message
    }
}

extension AppState: LibraryOrganizationHost {
    func applyEditedWorkout(_ workout: RunWorkout) {
        replaceInMemoryWorkout(workout, isSaved: true)
        if selectedWorkout?.id == workout.id {
            selectedWorkout = workout
        }
        if comparisonViewModel.comparisonWorkout?.id == workout.id {
            comparisonViewModel.comparisonWorkout = workout
        }
        analysisContexts.remove(workout.id)
    }
}

extension AppState: PersonalRecordsHost {
    var isPersonalRecordsWorkspaceActive: Bool {
        workspaceMode == .personalRecords
    }

    var activeLibrarySmartCollectionID: UUID? {
        if case .smartCollection(let id, _) = workoutLibrary.queryContext {
            return id
        }
        return nil
    }

    func personalRecordsRefreshInputs() -> PersonalRecordsRefreshInputs {
        PersonalRecordsRefreshInputs(
            workouts: workouts,
            entries: workoutLibrary.entries,
            documents: workoutLibrary.searchDocuments,
            smartCollections: libraryOrganization.smartCollections,
            currentQuery: workoutLibrary.currentRuntimeQuery()
        )
    }

    func replaceInMemoryWorkout(_ workout: RunWorkout, isSaved: Bool) {
        workoutDetails.workoutDidChange(workout, isSaved: isSaved)
        if let index = workoutIndex(id: workout.id) {
            workouts[index] = WorkoutSummary(workout)
        }
    }
}

extension AppState: TrainingLoadHost {
    var isTrendsWorkspaceActive: Bool {
        workspaceMode == .trends
    }

    func refreshTrends() {
        navigation.refreshTrends()
    }
}

extension AppState: ElevationCorrectionHost {
    func canEditLibraryMetadata(_ workout: RunWorkout) -> Bool {
        libraryOrganization.canEditLibraryMetadata(workout)
    }

    func forgetAnalysisContext(for workoutID: UUID) {
        analysisContexts.remove(workoutID)
    }

    /// Applies runs whose elevation changed — a correction written or removed
    /// — to everything that shows elevation: the library and its entries, the
    /// selected and comparison runs (keeping the replay position), cached
    /// analysis contexts, and the biggest-ascent record behind the Overview
    /// badges. Trends and Records refresh now only while on screen; their
    /// caches key on each run's ascent, so they recompute when next opened.
    func applyElevationChanges(_ changed: [RunWorkout]) {
        guard !changed.isEmpty else { return }
        for workout in changed {
            replaceInMemoryWorkout(workout, isSaved: true)
        }
        showElevationChanges(open: changed)
    }

    /// Ends a library pass, whose corrected runs are in memory as summaries:
    /// the runs on screen are read again with their corrected route.
    func finishElevationPass(correctedIDs: Set<UUID>) async {
        guard !correctedIDs.isEmpty else { return }
        var open: [RunWorkout] = []
        for id in Set([selectedWorkout?.id, comparisonViewModel.comparisonWorkout?.id].compactMap { $0 })
        where correctedIDs.contains(id) {
            if let workout = await loadWorkout(id: id) {
                open.append(workout)
            }
        }
        showElevationChanges(open: open)
    }

    private func showElevationChanges(open changed: [RunWorkout]) {
        for workout in changed {
            analysisContexts.remove(workout.id)
            if comparisonViewModel.comparisonWorkout?.id == workout.id {
                comparisonViewModel.comparisonWorkout = workout
            }
        }
        if let selectedID = selectedWorkout?.id,
           let updated = changed.last(where: { $0.id == selectedID }) {
            let replay = replayController.state
            selectedWorkout = updated
            detectedSegments = updated.segments
            selectedSegment = nil
            replayController.restore(
                workout: updated,
                elapsedSeconds: replay.currentTime,
                playbackSpeed: replay.playbackSpeed
            )
        }
        syncLibraryIndex()
        bumpPersonalRecordsLibraryRevision()
        if workspaceMode == .trends {
            navigation.refreshTrends()
        }
        if workspaceMode == .personalRecords {
            personalRecords.refreshPersonalRecords()
        }
        requestSessionSave()
    }
}

extension AppState: WorkoutImportHost {
    func showWorkoutLibrary(restoreManualQuery: Bool) {
        navigation.showWorkoutLibrary(restoreManualQuery: restoreManualQuery)
    }

    func showPersonalHeatmap() {
        navigation.showPersonalHeatmap()
    }

    func adoptCommittedImport(_ workout: RunWorkout) {
        libraryLoader.adoptCommittedImport(workout)
    }

    func reloadLibraryAfterBatchCommit(onLoadFailure: (String) -> Void) async {
        await libraryLoader.reloadLibraryAfterBatchCommit(onLoadFailure: onLoadFailure)
    }
}
