import Foundation
import Observation
import RunPlayCore

/// What the import model needs from the application state.
protocol WorkoutImportHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var libraryWorkoutIDs: Set<UUID> { get }
    var operationState: LibraryOperationState { get set }
    /// False until the library has loaded, and while an operation runs or a
    /// sheet, alert or file panel is open.
    var canImportOpenedFile: Bool { get }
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
    func presentError(_ message: String)
}

/// Owns every way a workout enters the library: single files, Strava
/// archives, multi-session FIT files and Apple Health exports, with their
/// review sheets.
@Observable
final class WorkoutImportModel {
    var archiveSession: ArchiveImportSession?
    var fitSessionImportSession: FITSessionImportSession?
    var appleHealthScan: AppleHealthScan?
    var appleHealthSession: AppleHealthImportSession?

    @ObservationIgnored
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
    @ObservationIgnored
    var archiveTask: Task<Void, Never>?
    /// Handle for the active multi-session FIT import task.
    @ObservationIgnored
    var fitImportTask: Task<Void, Never>?
    /// Handle for the active Apple Health scan/import task.
    @ObservationIgnored
    var appleHealthTask: Task<Void, Never>?

    /// Files opened from Finder, the Dock or a drop that are not imported yet.
    @ObservationIgnored
    var openedFiles: [URL] = []
    /// Imports `openedFiles` one at a time until none is left.
    @ObservationIgnored
    var openedFilesTask: Task<Void, Never>?
    /// True while an opened file is being imported or its review is open.
    var isImportingOpenedFile = false
    /// True while an opened archive is being routed to its review.
    @ObservationIgnored
    var isRoutingOpenedArchive = false
    /// Why the opened archive did not reach a review.
    @ObservationIgnored
    var openedArchiveFailure: String?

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
        openedFilesTask?.cancel()
    }

    /// True while an import review sheet or Apple Health scan is open.
    var isPresentingImportSession: Bool {
        archiveSession != nil
            || fitSessionImportSession != nil
            || appleHealthSession != nil
    }

    /// The runs the library actually holds.
    ///
    /// While the app shows bundled demos in place of an empty library, those
    /// demos are in `workouts` but not in the library, so they must neither flag
    /// a run as already imported nor make an import skip it.
    var storedWorkouts: [WorkoutSummary] {
        guard let host else { return [] }
        let libraryWorkoutIDs = host.libraryWorkoutIDs
        return host.workouts.filter { libraryWorkoutIDs.contains($0.id) }
    }

    // MARK: - Single file

    /// Announces the import, with the elevation correction summary when one ran.
    func announceImportCompleted(_ workout: RunWorkout, filename: String) {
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
    /// `.importing(filename:)` while in progress. Waits for opened files that
    /// are being imported, and returns without importing when any other import
    /// is open; `openFiles(_:)` waits instead.
    func importWorkout(from url: URL) async {
        await waitForOpenedFiles()
        guard importService != nil, storeActor != nil,
              host?.operationState == .idle,
              !isPresentingImportSession
        else {
            return
        }
        switch await importFile(from: url, skipsDuplicates: false) {
        case .imported(let workout):
            host?.selectWorkout(workout, persistSelection: false)
            announceImportCompleted(workout, filename: url.lastPathComponent)
        case .cancelled:
            announcementPolicy.handle(.importCancelled)
        case .failed(let message):
            host?.presentError(message)
            announcementPolicy.handle(.importFailed(message: message))
        case .reviewing, .duplicate:
            break
        }
    }

    /// How the import of one workout file ended. The caller reports it.
    enum FileImportOutcome {
        /// Saved and in the library, but not selected.
        case imported(RunWorkout)
        /// The library holds a workout made from the same file content.
        case duplicate
        /// The FIT review sheet opened.
        case reviewing
        case cancelled
        case failed(String)
    }

    /// Parse and save one workout file, or open the FIT review for it.
    func importFile(from url: URL, skipsDuplicates: Bool) async -> FileImportOutcome {
        guard let importService, let storeActor else { return .cancelled }
        // Only FIT containers are scanned for multiple sessions. GPX, TCX, and
        // JSON always take the direct path.
        if url.pathExtension.lowercased() == "fit" {
            switch await presentFITSessionReview(from: url) {
            case .presented: return .reviewing
            case .cancelled: return .cancelled
            case .rejected(let message): return .failed(message)
            // The importer reports an unreadable container in its own words.
            case .notNeeded, .unreadable: break
            }
        }

        let filename = url.lastPathComponent
        host?.operationState = .importing(filename: filename)
        defer { host?.operationState = .idle }

        do {
            var workout = try await importService.importWorkout(from: url)
            try Task.checkCancellation()
            if skipsDuplicates, isInLibrary(workout) { return .duplicate }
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
                return .failed(studioLocalized(
                    "Imported but could not save to your library. Check available storage and app permissions. Details: \(error.localizedDescription)"
                ))
            }
            try Task.checkCancellation()
            // Route-group assignment runs asynchronously after the commit:
            // the import is durable, the run appears on its route when the
            // pass finishes, and an interrupted pass leaves the nil marker.
            host?.adoptCommittedImport(workout)
            return .imported(workout)
        } catch is CancellationError {
            return .cancelled
        } catch {
            let importError = error as? WorkoutImportError ?? .parsingError(error.localizedDescription)
            return .failed(importErrorMessage(for: importError, filename: filename))
        }
    }

    /// Whether the library holds a workout made from the same file content.
    private func isInLibrary(_ workout: RunWorkout) -> Bool {
        guard let hash = workout.importProvenance?.contentSHA256 else { return false }
        return storedWorkouts.contains { $0.importProvenance?.contentSHA256 == hash }
    }

    /// Reports a failed import: in the summary while opened files are being
    /// imported, otherwise in an alert and an announcement.
    func reportImportFailure(_ message: String) {
        if isRoutingOpenedArchive {
            openedArchiveFailure = message
        } else {
            host?.presentError(message)
            announcementPolicy.handle(.importFailed(message: message))
        }
    }

    /// Announces that the user cancelled a scan or closed a review. The summary
    /// of opened files says so for an opened file.
    func announceImportCancelled() {
        guard !isImportingOpenedFile else { return }
        announcementPolicy.handle(.importCancelled)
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
