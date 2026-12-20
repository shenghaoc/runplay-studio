import Foundation
import RunPlayCore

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

/// Owns every way a workout enters the library: single files, Strava
/// archives, multi-session FIT files and Apple Health exports, with their
/// review sheets.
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
    let elevationCorrection: ElevationCorrectionModel
    let libraryOrganization: LibraryOrganizationModel

    /// Handle for the active archive scan/import task.
    var archiveTask: Task<Void, Never>?
    /// Handle for the active multi-session FIT import task.
    var fitImportTask: Task<Void, Never>?
    /// Handle for the active Apple Health scan/import task.
    var appleHealthTask: Task<Void, Never>?

    init(
        storeActor: WorkoutLibraryStoreActor?,
        importService: WorkoutImportServicing?,
        archiveService: (any WorkoutArchiveScanning & WorkoutArchiveImporting)?,
        fitSessionService: (any FITFileScanning & FITSessionBatchImporting)?,
        appleHealthArchiveService: AppleHealthArchiveService?,
        announcementPolicy: AccessibilityAnnouncementPolicy,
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

    /// Wording for the parse-level failures, shared by every file-based import
    /// entry point so it cannot drift between them.
    ///
    /// These three cases do not depend on how the file was selected. Returns
    /// nil for `.unsupportedFormat` and `.fileNotFound`, whose wording depends
    /// on the entry point and is therefore owned by each caller.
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
