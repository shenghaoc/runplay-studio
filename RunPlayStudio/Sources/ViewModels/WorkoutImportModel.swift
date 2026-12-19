import Foundation
import RunPlayCore
import RunPlayPlatform

/// What the import model needs from the application state.
@MainActor
protocol WorkoutImportHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var libraryWorkoutIDs: Set<UUID> { get }
    var operationState: LibraryOperationState { get set }
    var errorMessage: String? { get }
    func workout(id: UUID) -> WorkoutSummary?
    /// Adopt a workout the store has just saved: the library, the records
    /// revision, the library index and route-group assignment.
    func adoptCommittedImport(_ workout: RunWorkout)
    /// Reload the authoritative library after a batch commit.
    func reloadLibraryAfterBatchCommit(onLoadFailure: (String) -> Void) async
    func selectWorkout(_ workout: RunWorkout?, persistSelection: Bool)
    /// Load a workout and select it, then run `then`.
    func openWorkout(id: UUID, persistSelection: Bool, then: (() -> Void)?)
    func showWorkoutLibrary(restoreManualQuery: Bool)
    func showPersonalHeatmap()
    func requestSessionSave(replay: Bool)
    func presentError(_ message: String)
}

/// Owns every way a workout enters the library: single files, watch
/// folders, Strava archives, multi-session FIT files and Apple Health
/// exports, with their review sheets.
@MainActor
final class WorkoutImportModel: ObservableObject {
    @Published var archiveSession: ArchiveImportSession?
    @Published var fitSessionImportSession: FITSessionImportSession?
    @Published var appleHealthScan: AppleHealthScan?
    @Published var appleHealthSession: AppleHealthImportSession?

    weak var host: (any WorkoutImportHost)?

    /// The persistence actor. Kept concrete: the batch importers take it
    /// as their staging target. Nil only in tests without persistence.
    let storeActor: WorkoutLibraryStoreActor?
    /// The import service for parsing workout files off the main actor.
    let importService: WorkoutImportServicing?
    /// Platform archive service (ZIP scan/import). Nil in tests without platform.
    let archiveService: (any WorkoutArchiveScanning & WorkoutArchiveImporting)?
    /// Core multi-session FIT scan/import service. Nil disables the review
    /// sheet entirely; every FIT file then follows the direct import path.
    let fitSessionService: (any FITFileScanning & FITSessionBatchImporting)?
    /// Apple Health `export.zip` reader. Nil disables the Apple Health review sheet.
    let appleHealthScanner: (any AppleHealthArchiveScanning)?
    /// Apple Health importer built over the same reader.
    let appleHealthImporter: AppleHealthImportService?
    let announcementPolicy: AccessibilityAnnouncementPolicy
    let trainingLoad: TrainingLoadModel
    let elevationCorrection: ElevationCorrectionModel
    let libraryOrganization: LibraryOrganizationModel

    /// Handle for the active archive scan/import task.
    var archiveTask: Task<Void, Never>?
    /// Handle for the active multi-session FIT import task.
    var fitImportTask: Task<Void, Never>?
    /// Handle for the active Apple Health scan/import task.
    var appleHealthTask: Task<Void, Never>?

    /// Watch-folder coordinator. Nil only in tests without watch folders;
    /// the app injects one rooted at the same library directory and calls
    /// `startWatchFolders()` after the library loads.
    private(set) var watchFolderCoordinator: WatchFolderCoordinator?

    init(
        storeActor: WorkoutLibraryStoreActor?,
        importService: WorkoutImportServicing?,
        archiveService: (any WorkoutArchiveScanning & WorkoutArchiveImporting)?,
        fitSessionService: (any FITFileScanning & FITSessionBatchImporting)?,
        appleHealthArchiveService: AppleHealthArchiveService?,
        announcementPolicy: AccessibilityAnnouncementPolicy,
        trainingLoad: TrainingLoadModel,
        elevationCorrection: ElevationCorrectionModel,
        libraryOrganization: LibraryOrganizationModel
    ) {
        self.storeActor = storeActor
        self.importService = importService
        self.archiveService = archiveService
        self.fitSessionService = fitSessionService
        self.appleHealthScanner = appleHealthArchiveService
        // The importer needs the concrete reader; it holds no state beyond it.
        self.appleHealthImporter = appleHealthArchiveService.map(AppleHealthImportService.init(archiveService:))
        self.announcementPolicy = announcementPolicy
        self.trainingLoad = trainingLoad
        self.elevationCorrection = elevationCorrection
        self.libraryOrganization = libraryOrganization
    }

    deinit {
        archiveTask?.cancel()
        fitImportTask?.cancel()
        appleHealthTask?.cancel()
    }

    /// True while an import review sheet or Apple Health scan is open.
    var isPresentingImportSession: Bool {
        archiveSession != nil
            || fitSessionImportSession != nil
            || appleHealthSession != nil
    }

    // MARK: - Single file

    /// Announces the import, with the elevation correction summary when one ran.
    private func announceImportCompleted(_ workout: RunWorkout, filename: String) {
        if let elevation = workout.demElevationCorrection?.importSummary(
            recordedAltitudeSensor: workout.recordedAltitudeSensor
        ) {
            announcementPolicy.handle(.importCompletedWithDetail(name: filename, detail: elevation))
        } else {
            announcementPolicy.handle(.importCompleted(name: filename))
        }
    }

    /// Import a workout from a file URL.
    ///
    /// Parsing and persistence run off the main actor. The UI shows
    /// `.importing(filename:)` while in progress.
    func importWorkout(from url: URL) async {
        guard let importService, let storeActor else { return }
        guard host?.operationState == .idle,
              archiveSession == nil,
              fitSessionImportSession == nil,
              appleHealthSession == nil
        else {
            return
        }

        // Only FIT containers are scanned for multiple sessions. GPX, TCX, and
        // JSON always take the direct path.
        if url.pathExtension.lowercased() == "fit",
           await presentFITSessionReviewIfNeeded(from: url) {
            return
        }

        let filename = url.lastPathComponent
        host?.operationState = .importing(filename: filename)
        defer { host?.operationState = .idle }

        do {
            var workout = try await importService.importWorkout(from: url)
            try Task.checkCancellation()
            // Correct elevation before the load re-stamp so the saved snapshot
            // is final; a correction that cannot finish keeps the import.
            workout = try await ElevationCorrectionModel.correctImportedElevation(
                of: workout,
                with: elevationCorrection.demImportCorrection
            )
            try Task.checkCancellation()
            // Importers analyze with the default profile; re-stamp the load
            // with the current one so fresh imports are never stale. One
            // native call, skipped entirely when the profile is default.
            workout.trainingLoad = try trainingLoad.recomputeTrainingLoad(
                for: workout,
                profile: trainingLoad.athleteProfile
            )
            do {
                try await storeActor.addWorkout(workout, select: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let message = studioLocalized(
                    "Imported but could not save to your library. Check available storage and app permissions. Details: \(error.localizedDescription)"
                )
                host?.presentError(message)
                announcementPolicy.handle(.importFailed(message: message))
                return
            }
            try Task.checkCancellation()
            // Route-group assignment runs asynchronously after the commit:
            // the import is durable, the run appears on its route when the
            // pass finishes, and an interrupted pass leaves the nil marker.
            host?.adoptCommittedImport(workout)
            // Selecting a workout exits heatmap / All Runs by design (current product policy).
            host?.selectWorkout(workout, persistSelection: false)
            host?.requestSessionSave(replay: false)
            announceImportCompleted(workout, filename: filename)
        } catch is CancellationError {
            // Cancelled — do not add to UI.
            announcementPolicy.handle(.importCancelled)
        } catch {
            let importError = error as? WorkoutImportError ?? .parsingError(error.localizedDescription)
            let message = importErrorMessage(for: importError, filename: filename)
            host?.presentError(message)
            announcementPolicy.handle(.importFailed(message: message))
        }
    }

    func importErrorMessage(for error: WorkoutImportError, filename: String) -> String {
        if let shared = Self.parseLevelImportErrorMessage(for: error, filename: filename) {
            return shared
        }
        switch error {
        case .unsupportedFormat(let ext):
            return studioLocalized("'\(filename)' uses the .\(ext) format, which isn't supported. Import a GPX, TCX, FIT, or JSON file instead.")
        case .fileNotFound:
            return studioLocalized("Couldn't find the selected file. Try importing again.")
        case .parsingError, .missingData, .invalidFormat:
            // Unreachable: handled by the shared helper above.
            return studioLocalized("'\(filename)' could not be imported.")
        }
    }

    /// Wording for the parse-level failures, shared by every import entry point
    /// so it cannot drift between them.
    ///
    /// These three are identical no matter how the file was selected: the user
    /// cannot act differently on a malformed file reached through a picker
    /// versus one that arrived in a watched folder. Returns nil for
    /// `.unsupportedFormat` and `.fileNotFound`, whose wording genuinely
    /// depends on the entry point and is therefore owned by each caller.
    static func parseLevelImportErrorMessage(
        for error: WorkoutImportError,
        filename: String
    ) -> String? {
        switch error {
        case .parsingError(let detail):
            return studioLocalized("'\(filename)' couldn't be parsed. \(detail)")
        case .missingData(let detail):
            return studioLocalized("'\(filename)' is missing required data. \(detail)")
        case .invalidFormat(let detail):
            return studioLocalized("'\(filename)' has an invalid format. \(detail)")
        case .unsupportedFormat, .fileNotFound:
            return nil
        }
    }
}

/// Watch-folder import execution.
///
/// The coordinator owns detection, settling, ledgering, and the recent-
/// imports panel; this extension owns the actual import through the same
/// pipeline a manual single-file import uses. It deliberately never sets
/// `operationState`, `errorMessage`, or `showingError`: watch-folder
/// results surface non-modally, and errors never spam alerts.
extension WorkoutImportModel {

    /// Import one settled watch-folder file through the existing pipeline.
    ///
    /// Behaviour by outcome:
    /// - Parse/persist success: training-load restamp, `addWorkout`, library
    ///   refresh, per-folder default tag, exactly the manual path minus the
    ///   modal state and selection change.
    /// - Multi-session FIT: returns `.awaitingReview` without importing; the
    ///   coordinator queues the file and the banner offers the existing
    ///   review sheet.
    /// - Duplicate workout identity: skipped, matching the manual path's
    ///   behaviour through `addWorkout`'s replace-by-id semantics — but the
    ///   watch path records a skip instead of silently replacing.
    /// - A cancelled task: `.cancelled`, which the coordinator neither records
    ///   nor ledgers, so the file is taken again by a later pass.
    /// - Any failure: a structured failed record and no alert. Speech is owned
    ///   by the coordinator, which announces one aggregate result per scan
    ///   pass — this extension deliberately never announces per file.
    func performWatchFolderImport(
        from url: URL,
        configuration: WatchFolderConfiguration
    ) async -> WatchFolderExecutionResult {
        guard let importService, let storeActor else {
            return .failed(studioLocalized("Watch-folder import is unavailable in this session."))
        }

        // Multi-session FIT containers need the review sheet; queue them
        // instead of blocking on a modal from a background scan.
        if url.pathExtension.lowercased() == "fit",
           await watchFolderFITNeedsReview(at: url) {
            return .awaitingReview
        }

        let filename = url.lastPathComponent
        do {
            var workout = try await importService.importWorkout(from: url)
            try Task.checkCancellation()
            workout = try await ElevationCorrectionModel.correctImportedElevation(
                of: workout,
                with: elevationCorrection.demImportCorrection
            )
            try Task.checkCancellation()
            workout.trainingLoad = try trainingLoad.recomputeTrainingLoad(
                for: workout,
                profile: trainingLoad.athleteProfile
            )
            do {
                try await storeActor.addWorkout(workout, select: false)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return .failed(studioLocalized("Imported but could not save to your library. \(error.localizedDescription)"))
            }
            try Task.checkCancellation()
            host?.adoptCommittedImport(workout)
            host?.requestSessionSave(replay: false)

            // A stored tag can predate normalisation, so normalise at the point of use.
            let tagName = WatchFolderConfiguration.normalizedTagName(configuration.defaultTagName)
            if !tagName.isEmpty {
                await libraryOrganization.applyWatchFolderTag(
                    name: tagName,
                    workoutID: workout.id
                )
            }
            return .imported(detail: workout.demElevationCorrection?.importSummary(
                recordedAltitudeSensor: workout.recordedAltitudeSensor
            ))
        } catch is CancellationError {
            return .cancelled
        } catch {
            let importError = error as? WorkoutImportError ?? .parsingError(error.localizedDescription)
            return .failed(Self.watchFolderFailureMessage(for: importError, filename: filename))
        }
    }

    /// Whether a FIT container requires the multi-session review sheet.
    ///
    /// Uses the existing scan service read-only; a scan failure means the
    /// direct importer should report the parse error, so it reads as "no
    /// review needed".
    private func watchFolderFITNeedsReview(at url: URL) async -> Bool {
        guard let fitSessionService else { return false }
        guard let result = try? await fitSessionService.scanFITFile(
                at: url,
                existingWorkouts: host?.workouts ?? [],
                progress: { _ in }
        ) else {
            return false
        }
        return result.routing == .review
    }

    /// Parse-level wording is shared with the manual import path so the two
    /// cannot drift; only the two cases whose meaning depends on *how* the file
    /// was reached are worded here, because "the selected file" and "import a
    /// file instead" are both wrong for a file that arrived by itself.
    private static func watchFolderFailureMessage(
        for error: WorkoutImportError,
        filename: String
    ) -> String {
        if let shared = WorkoutImportModel.parseLevelImportErrorMessage(for: error, filename: filename) {
            return shared
        }
        switch error {
        case .unsupportedFormat(let ext):
            return studioLocalized("'\(filename)' uses the .\(ext) format, which isn't supported. Watch folders import GPX, TCX, FIT, and JSON files.")
        case .fileNotFound:
            return studioLocalized("'\(filename)' disappeared before it could be imported.")
        case .parsingError, .missingData, .invalidFormat:
            // Unreachable: handled by the shared helper above.
            return studioLocalized("'\(filename)' could not be imported.")
        }
    }

    /// Present the existing multi-session FIT review sheet for a queued
    /// watch-folder file (banner "Review…" action). A file that can no
    /// longer be read shows its error, and the result carries the message
    /// for the coordinator to record.
    @discardableResult
    func presentWatchFolderFITReview(for url: URL) async -> WatchFolderReviewResult {
        let presentation = await presentFITSessionReview(from: url)
        if let session = fitSessionImportSession, session.fileURL == url {
            session.isWatchFolderReview = true
        }
        switch presentation {
        case .presented:
            return .presented
        case .notNeeded:
            return .notNeeded
        case .rejected(let message):
            return .failed(message)
        case .unreadable(let error):
            let filename = url.lastPathComponent
            let message = error.map { Self.watchFolderFailureMessage(for: $0, filename: filename) }
                ?? studioLocalized("'\(filename)' could not be imported.")
            host?.presentError(message)
            return .failed(message)
        }
    }

    /// Create and wire the watch-folder coordinator. Split from init so the
    /// coordinator can call back into this model through closures.
    func attachWatchFolderCoordinator(
        store: FileWatchFolderStore,
        digest: any ContentDigesting,
        policy: WatchFolderScanPolicy = .default
    ) {
        guard watchFolderCoordinator == nil else { return }
        let coordinator = WatchFolderCoordinator(
            store: store,
            digest: digest,
            policy: policy
        )
        coordinator.importExecutor = { [weak self] url, configuration in
            guard let self else { return .failed(studioLocalized("AppState unavailable.")) }
            return await self.performWatchFolderImport(
                from: url,
                configuration: configuration
            )
        }
        coordinator.reviewPresenter = { [weak self] url in
            guard let self else { return .presented }
            return await self.presentWatchFolderFITReview(for: url)
        }
        coordinator.canImportNow = { [weak self] in
            guard let self, let host = self.host else { return false }
            return host.operationState == .idle
                && !self.isPresentingImportSession
        }
        // Watch-folder results are non-modal, so speech is the only signal for
        // a background import completing, failing, or a folder disappearing.
        // The coordinator aggregates per pass; it never announces per file.
        coordinator.announce = { [weak self] event in
            self?.announcementPolicy.handle(event)
        }
        watchFolderCoordinator = coordinator
    }

    /// Begin watching after the library has loaded (called from
    /// `AppState.start()`), so watch-folder imports land on a fully loaded
    /// library.
    func startWatchFolders() {
        watchFolderCoordinator?.start()
    }
}
