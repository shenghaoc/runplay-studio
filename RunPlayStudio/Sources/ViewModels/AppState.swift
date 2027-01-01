import Observation
import Foundation
import RunPlayCore
import SwiftUI

import UniformTypeIdentifiers

/// An error for the application's alert.
struct AppError: Identifiable {
    let id = UUID()
    let message: String
    /// The run that could not be read, when the error is about one.
    var unreadableWorkoutID: UUID?
    /// Where the old library would go, when the alert offers to move it aside
    /// and start with an empty one.
    var oldLibraryFolder: URL?
}

/// Main application state manager.
@Observable
final class AppState {
    var workouts: [WorkoutSummary] = []
    /// The open workout, with its route.
    var selectedWorkout: RunWorkout? {
        didSet {
            unrestoredWorkoutID = nil
            skippedRestoreID = nil
        }
    }
    /// The stored workout that is still opening at launch, or that a read
    /// failure kept from opening, until a workout is selected.
    private var unrestoredWorkoutID: UUID?
    /// The workout to open at the next launch.
    var workoutIDToRemember: UUID? { unrestoredWorkoutID ?? selectedWorkout?.id }
    /// The workout being loaded to become `selectedWorkout`.
    private(set) var openingWorkoutID: UUID?
    var showImporter = false
    var showArchiveImporter = false
    /// Whether the Apple Health export file picker is on screen.
    var showAppleHealthImporter = false
    /// Whether the elevation settings' folder picker is on screen.
    var showDEMFolderImporter = false
    /// The errors that the user has not dismissed, oldest first. The alert
    /// shows the first one.
    private(set) var errors: [AppError] = []
    var errorMessage: String? { errors.first?.message }
    /// Whether the error alert is on screen. Dismissing it removes its error;
    /// `ContentView` then calls `showNextError()`.
    var showingError = false {
        didSet {
            guard oldValue, !showingError else { return }
            if !errors.isEmpty { errors.removeFirst() }
            isErrorAlertClosing = true
        }
    }
    /// From the dismissal until the alert has gone. An alert that opens in
    /// this time stays empty.
    private var isErrorAlertClosing = false
    var detectedSegments: [SegmentHighlight] = []
    var selectedSegment: SegmentHighlight?

    /// A distance range highlighted on the workout map and charts, set by
    /// Personal Records navigation. Transient: cleared when another workout is
    /// selected; never persisted in the session.
    var highlightedWorkoutRange: HighlightedWorkoutRange?

    /// Increments whenever the in-memory library's record windows change
    /// (load, import, delete, backfill update), so derived UI such as the
    /// workout Overview badges can recompute without walking the library on
    /// replay ticks.
    private(set) var personalRecordsLibraryRevision = 0

    func bumpPersonalRecordsLibraryRevision() {
        personalRecordsLibraryRevision += 1
    }

    var operationState: LibraryOperationState = .idle {
        didSet { keepMacAwakeDuringBatchImport() }
    }
    private let systemActivities: any SystemActivities
    @ObservationIgnored
    private var batchImportActivity: (any NSObjectProtocol)?

    /// An archive can take minutes to scan and to import. Every import of
    /// several runs sets `operationState`, however it ends.
    private func keepMacAwakeDuringBatchImport() {
        let isBatchImport = switch operationState {
        case .scanning, .importingBatch: true
        case .idle, .loadingLibrary, .importing, .deleting: false
        }
        if isBatchImport, batchImportActivity == nil {
            batchImportActivity = systemActivities.beginActivity(
                reason: "Import of several runs" // l10n-exempt: a diagnostic string for pmset, not shown in the app
            )
        } else if !isBatchImport, let activity = batchImportActivity {
            systemActivities.endActivity(activity)
            batchImportActivity = nil
        }
    }

    /// True once `start()` has put a library, or the demos, on screen.
    private(set) var hasStarted = false
    /// The one startup of this process; see `startOnce()`.
    private var startup: Task<Void, Never>?
    /// The App Intent requests for a run that are running or have opened their
    /// run. The selection of the last session is not restored over that run.
    var outsideOpenRequestCount = 0
    /// The last session's selection, when a request kept it from being
    /// restored; until a workout is selected.
    private var skippedRestoreID: String?
    /// Whether a view presents a sheet of its own; `ContentView` sets it.
    var isViewPresentationActive = false

    /// Requests the All Runs view to present the collection manager. This is
    /// shared workspace state so a sidebar action survives the destination
    /// transition instead of relying on a notification that a new view may
    /// not yet be observing.
    var showSmartCollectionsManager = false

    /// True when a library was read from the store or saved to it, even an empty
    /// one shown as bundled demos; false when the read failed. Favourite and
    /// metadata actions also need the workout's ID in `libraryWorkoutIDs`.
    var hasPersistedLibrary = false
    /// True after the startup library read fails and demos are shown, until
    /// a library loads; the remembered workout is then kept, not cleared.
    var libraryLoadFailed = false

    /// IDs known to exist in the persisted library.
    /// Bundled demos are never added here, even if still shown in-session.
    var libraryWorkoutIDs: Set<UUID> = []

    /// Single source of truth for which workspace is visible. Changed by
    /// `AppState`, `navigation` and the comparison model, never directly by a
    /// view.
    var workspaceMode: AppWorkspaceMode = .workout

    /// Presentation state for the open workout. `ContentView` mirrors the
    /// detail tab to scene storage; the map display mode is transient.
    var workoutDetailTab = WorkoutDetailView.ViewTab.overview
    var workoutMapDisplayMode = RouteMapDisplayMode.twoD

    /// Owns the comparison run, alignment mode, Route-Aware DTW load
    /// state, cache, and mapping.
    let comparisonViewModel: ComparisonViewModel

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

    /// Show an application error alert, after the ones already waiting.
    func presentError(_ message: String) {
        presentError(AppError(message: message))
    }

    /// Report a library that could not be loaded, and offer to start fresh.
    func presentLibraryLoadError(_ message: String) {
        guard let folder = storeActor?.unusedFolderForOldLibrary() else { return presentError(message) }
        let offer = studioLocalized("“Move Aside and Start Fresh” moves the old library to \(folder.path) and starts an empty one. No run is deleted.")
        presentError(AppError(message: message + "\n\n" + offer, oldLibraryFolder: folder))
    }

    /// A message that is on screen or waiting is not shown again.
    private func presentError(_ error: AppError) {
        guard !errors.contains(where: { $0.message == error.message }) else { return }
        errors.append(error)
        if !isErrorAlertClosing { showingError = true }
    }

    /// Show the next waiting error. The view calls this when the last alert
    /// has closed.
    func showNextError() {
        isErrorAlertClosing = false
        if !showingError, !errors.isEmpty { showingError = true }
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
    let personalHeatmap: PersonalHeatmapViewModel
    let trends: TrendsViewModel
    let personalRecords: PersonalRecordsViewModel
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
            || !errors.isEmpty
    }

    var canImportOpenedFile: Bool {
        hasStarted
            && operationState == .idle
            && !isModalPresentationActive
            && !isViewPresentationActive
            && !showDEMFolderImporter
    }

    /// The store actor for persistence. Nil only in tests without persistence.
    let storeActor: WorkoutLibraryStoreActor?

    /// Owns single-file and batch imports with their sheets.
    let imports: WorkoutImportModel
    /// Deletes workouts from the persisted library.
    let deletion: WorkoutDeletionModel
    /// Undo and redo for library edits: name, notes, tags and favourite.
    let libraryUndo = LibraryUndoModel()
    /// The name and notes in the All Runs inspector.
    let detailsEditor: WorkoutDetailsEditor

    /// Retained, injectable policy shared by app-owned transition models.
    let announcementPolicy: AccessibilityAnnouncementPolicy

    /// The load behind `openingWorkoutID`. Internal so tests can await it
    /// directly instead of polling `openingWorkoutID` on a timer.
    @ObservationIgnored
    var openingTask: Task<Void, Never>?
    /// The workout whose failed load the error alert reports.
    var failedOpeningWorkoutID: UUID? { errors.first?.unreadableWorkoutID }
    /// The workout that the last `openWorkout` could not load, until another
    /// load or selection. Its alert can still wait behind another error.
    @ObservationIgnored
    private var lastUnopenedWorkoutID: UUID?
    /// Handle for the current selection persistence task. Internal so tests can
    /// await the write they triggered instead of sleeping for it.
    @ObservationIgnored
    var selectionTask: Task<Void, Never>?

    /// Create AppState with injectable services.
    ///
    /// This initializer does **not** launch background tasks. Call `start()` to
    /// load the persisted library asynchronously.
    ///
    /// - Parameters:
    ///   - storeActor: The persistence actor. Pass `nil` to skip persistence (tests only).
    ///   - importService: The import service. Pass `nil` to skip import (tests only).
    ///   - elevationStore: Corrects elevation in place of `storeActor` (tests only).
    ///   - systemActivities: Keeps the Mac awake during an import of several runs.
    init(
        storeActor: WorkoutLibraryStoreActor? = nil,
        importService: WorkoutImportServicing? = nil,
        archiveService: StravaArchiveService? = nil,
        fitSessionService: FITSessionImportService? = nil,
        appleHealthArchiveService: AppleHealthArchiveService? = nil,
        garminService: GarminConnectImportService? = nil,
        garminKeyStore: GarminKeyStore = .keychain,
        demSettingsStore: FileDEMTileSettingsStore? = nil,
        elevationStore: (any WorkoutElevationCorrecting)? = nil,
        systemActivities: any SystemActivities = NoSystemActivities(),
        accessibilityAnnouncer: any AccessibilityAnnouncing
    ) {
        let announcementPolicy = AccessibilityAnnouncementPolicy(
            announcer: accessibilityAnnouncer
        )
        self.storeActor = storeActor
        self.systemActivities = systemActivities
        let workoutDetails = WorkoutDetailLoader(store: storeActor)
        self.workoutDetails = workoutDetails
        self.elevationCorrection = ElevationCorrectionModel(
            store: elevationStore ?? storeActor,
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
        self.detailsEditor = WorkoutDetailsEditor(organization: libraryOrganization)
        self.deletion = WorkoutDeletionModel(store: storeActor)
        self.imports = WorkoutImportModel(
            storeActor: storeActor,
            importService: importService,
            archiveService: archiveService,
            fitSessionService: fitSessionService,
            appleHealthArchiveService: appleHealthArchiveService,
            garminService: garminService,
            garminKeyStore: garminKeyStore,
            announcementPolicy: announcementPolicy,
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
        libraryOrganization.host = self
        libraryOrganization.undo = libraryUndo
        libraryUndo.onFailure = { [weak self] in
            self?.presentError(studioLocalized("That change could not be undone or redone, so the undo history was cleared."))
        }
        elevationCorrection.host = self
        imports.host = self
    }

    /// Convenience init for production: creates real services rooted at the given directory.
    convenience init(libraryRoot: URL, accessibilityAnnouncer: any AccessibilityAnnouncing) {
        let store = SwiftDataWorkoutLibraryStore(rootURL: libraryRoot)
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
            garminService: GarminConnectImportService(),
            demSettingsStore: FileDEMTileSettingsStore(rootURL: libraryRoot),
            systemActivities: ProcessInfoActivities(),
            accessibilityAnnouncer: accessibilityAnnouncer
        )
    }

    deinit {
        openingTask?.cancel()
        selectionTask?.cancel()
    }

    // MARK: - Startup

    /// Load the persisted library asynchronously.
    ///
    /// Call from `.task` on the root view. Sets `operationState` to
    /// `.loadingLibrary` while loading and `.idle` when complete.
    /// Always resets to `.idle` even if the task is cancelled.
    func start() async {
        defer { hasStarted = true }
        elevationCorrection.openDEMTileFolder()
        guard let storeActor else {
            libraryLoader.loadSampleWorkouts()
            announcementPolicy.handle(.libraryLoaded(count: workouts.count))
            return
        }

        operationState = .loadingLibrary
        defer {
            operationState = .idle
        }

        let result = await storeActor.loadLibrary()
        await libraryLoader.applyLibraryLoadResult(result)
        announcementPolicy.handle(.libraryLoaded(count: workouts.count))
        // The list is on screen: now delete what an interrupted import left.
        // A library that could not be read stays as it is.
        if !libraryLoadFailed {
            await storeActor.recoverStaleState()
        }
    }

    /// Replace a library that could not be loaded with an empty one, at the
    /// user's request. The old library is moved to `folder`; when it can be
    /// loaded after all, it is used and nothing is moved.
    func startFreshLibrary(movingOldLibraryTo folder: URL) async {
        guard let storeActor, libraryLoadFailed, operationState == .idle else { return }
        operationState = .loadingLibrary
        defer { operationState = .idle }
        do {
            let result = try await storeActor.startFresh(movingOldLibraryTo: folder)
            let rememberedID = unrestoredWorkoutID
            await libraryLoader.applyLibraryLoadResult(result)
            if case .workouts = result, let rememberedID {
                await restoreSelectedWorkoutFromStorage(rememberedID.uuidString)
            } else if !libraryLoadFailed {
                unrestoredWorkoutID = nil
            }
            announcementPolicy.handle(.libraryLoaded(count: workouts.count))
        } catch {
            presentError(error.localizedDescription)
        }
    }

    /// `start()`, at most once in the life of the process.
    ///
    /// The window asks for the library, and so does an App Intent that the
    /// system runs before the window exists. The load is not cancelled with
    /// either caller.
    func startOnce() async {
        if startup == nil {
            startup = Task(name: "startApp") { await self.start() }
        }
        await startup?.value
    }

    // MARK: - Selection

    /// Restore the selected workout recorded by SwiftUI scene storage.
    ///
    /// An absent value keeps the library's normal startup selection. A
    /// workout that is gone, or that cannot be read now, falls back to no
    /// selection; `workoutIDToRemember` keeps the unreadable one. A selection
    /// or workspace change made during the restore wins over it.
    /// A run that an App Intent asked for wins too, also when it was asked
    /// for before the restore; a request that fails lets the restore go on.
    func restoreSelectedWorkoutFromStorage(_ rawID: String) async {
        guard !rawID.isEmpty else { return }
        guard outsideOpenRequestCount == 0 else {
            skippedRestoreID = rawID
            return
        }
        guard let id = UUID(uuidString: rawID) else {
            selectWorkout(nil, persistSelection: false)
            return
        }
        // A newer selection that supersedes this one may still be loading when
        // this returns, so the stored ID stays until a selection succeeds.
        unrestoredWorkoutID = id
        if workout(id: id) != nil {
            await openWorkoutAndWait(id: id, persistSelection: false)
            // Restored, or superseded by a newer request.
            guard lastUnopenedWorkoutID == id else { return }
        }
        let readFailed = lastUnopenedWorkoutID == id || libraryLoadFailed
        selectWorkout(nil, persistSelection: false)
        unrestoredWorkoutID = readFailed ? id : nil
    }

    /// Restore the last session's selection when a request that failed kept
    /// it from being restored, and nothing has been selected since.
    func restoreSkippedSelection() async {
        guard outsideOpenRequestCount == 0, let rawID = skippedRestoreID else { return }
        skippedRestoreID = nil
        await restoreSelectedWorkoutFromStorage(rawID)
    }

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
            selectWorkout(workout, persistSelection: persistSelection)
            then?()
            return
        }
        openingTask?.cancel()
        lastUnopenedWorkoutID = nil
        openingWorkoutID = id
        openingTask = Task(name: "openWorkout") { [weak self] in
            let workout = await self?.loadWorkout(id: id)
            guard let self, !Task.isCancelled else { return }
            cancelOpening()
            if let workout {
                selectWorkout(workout, persistSelection: persistSelection)
                then?()
            } else {
                lastUnopenedWorkoutID = id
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
        lastUnopenedWorkoutID = nil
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
                presentError(AppError(
                    message: studioLocalized("The run could not be opened: \(error.localizedDescription)"),
                    unreadableWorkoutID: id
                ))
            }
            return nil
        }
    }

    /// Select a loaded workout for viewing.
    ///
    /// Selecting a workout leaves a library-level workspace and, when the
    /// workout is the comparison run, clears the comparison.
    ///
    /// UI state updates immediately. If `persistSelection` is true, the
    /// library write is asynchronous with last-write-wins semantics.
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
                } catch is CancellationError {
                    // A newer selection superseded this one.
                } catch {
                    self?.presentError(studioLocalized("Selection changed, but could not be saved: \(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: - Deletion

    /// Delete a workout.
    ///
    /// The library write runs off the main actor. UI state updates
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
        // library never names a run that cannot be shown, and the deleted
        // workout gives way to it and not to an empty workspace.
        var successor: RunWorkout?
        if selectedWorkout?.id == id, let next = workouts.first(where: { $0.id != id }) {
            successor = await loadWorkout(id: next.id)
        }
        let newSelectedID = successor?.id
        let outcome = await libraryUndo.inOrder { [self] in
            let outcome = await deletion.delete(workoutID: id, newSelectedID: newSelectedID)
            if outcome == .deleted {
                // The recorded edits can name this run, and it does not come back.
                libraryUndo.forgetAll()
            }
            return outcome
        }
        switch outcome {
        case .deleted:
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
    }

    /// Abandons the workout when it is being read to become the selection or
    /// the comparison run.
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
        // coherent across replaceLibrary without reloading the library.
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

extension AppState {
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

extension AppState {
    func applyHeatmapOrganization(_ organization: WorkoutLibraryOrganizationSnapshot) {
        personalHeatmap.applyOrganization(organization)
    }

    func adoptSmartCollections(_ collections: [WorkoutSmartCollection]) {
        libraryOrganization.smartCollections = collections
    }

    func adoptRouteGroupMerge(sourceID: UUID, into targetID: UUID) {
        workoutLibrary.redirectMergedRouteGroup(sourceID: sourceID, into: targetID)
        personalHeatmap.redirectMergedRouteGroup(sourceID: sourceID, into: targetID)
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

extension AppState {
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

extension AppState {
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

extension AppState {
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
    /// badges. Trends and Records refresh now only while on screen; they
    /// recompute when next opened.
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
    }
}

extension AppState {
    func adoptCommittedImport(_ workout: RunWorkout) {
        libraryLoader.adoptCommittedImport(workout)
    }

    func reloadLibraryAfterBatchCommit(onLoadFailure: (String) -> Void) async {
        await libraryLoader.reloadLibraryAfterBatchCommit(onLoadFailure: onLoadFailure)
    }
}
