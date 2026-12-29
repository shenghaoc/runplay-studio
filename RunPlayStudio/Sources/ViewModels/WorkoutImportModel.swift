import Foundation
import Observation
import RunPlayCore

/// Owns every way a workout enters the library: single files, Strava
/// archives, FIT files with several runs, Apple Health exports and Garmin
/// Connect, with the one import screen.
@Observable
final class WorkoutImportModel {
    /// The archive scan in progress.
    var batchScan: BatchImportScan?
    /// The import that the import screen shows.
    var batchSession: BatchImportSession?
    /// The key and start date of a Garmin Connect import, while the import
    /// screen asks for them.
    var garminSetup: GarminImportSetup?
    /// Garmin refused the saved key, so the setup asks for a new one.
    @ObservationIgnored
    var wasGarminKeyRejected = false
    /// The saved key is being deleted. macOS can ask the user first.
    var isRemovingGarminKey = false

    @ObservationIgnored
    weak var host: AppState?

    /// The persistence actor. Nil only in tests without persistence.
    let storeActor: WorkoutLibraryStoreActor?
    /// The import service for parsing workout files off the main actor.
    let importService: WorkoutImportServicing?
    /// Strava archive scan and import. Nil disables archive import.
    let archiveService: StravaArchiveService?
    /// Scan and import of FIT files with several runs. When nil, every FIT
    /// file follows the direct import path.
    let fitSessionService: FITSessionImportService?
    /// Apple Health `export.zip` reader. Nil disables Apple Health import.
    let appleHealthArchiveService: AppleHealthArchiveService?
    /// List and download of the user's runs. Nil disables Garmin import.
    let garminService: GarminConnectImportService?
    let garminKeyStore: GarminKeyStore
    let announcementPolicy: AccessibilityAnnouncementPolicy
    let elevationCorrection: ElevationCorrectionModel
    let libraryOrganization: LibraryOrganizationModel

    /// The archive scan or the import of several runs in progress.
    @ObservationIgnored
    var batchTask: Task<Void, Never>?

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
        archiveService: StravaArchiveService?,
        fitSessionService: FITSessionImportService?,
        appleHealthArchiveService: AppleHealthArchiveService?,
        garminService: GarminConnectImportService?,
        garminKeyStore: GarminKeyStore,
        announcementPolicy: AccessibilityAnnouncementPolicy,
        elevationCorrection: ElevationCorrectionModel,
        libraryOrganization: LibraryOrganizationModel
    ) {
        self.storeActor = storeActor
        self.importService = importService
        self.archiveService = archiveService
        self.fitSessionService = fitSessionService
        self.appleHealthArchiveService = appleHealthArchiveService
        self.garminService = garminService
        self.garminKeyStore = garminKeyStore
        self.announcementPolicy = announcementPolicy
        self.elevationCorrection = elevationCorrection
        self.libraryOrganization = libraryOrganization
    }

    deinit {
        batchTask?.cancel()
        openedFilesTask?.cancel()
    }

    /// True while the import screen is open, a scan or a setup included.
    var isPresentingImportSession: Bool {
        batchSession != nil || batchScan != nil || garminSetup != nil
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
        /// The import screen opened.
        case reviewing
        case cancelled
        case failed(String)
    }

    /// Parse and save one workout file. A FIT file with several runs opens the
    /// import screen, or fails when `reviewsSessions` is false. With
    /// `selectsRun`, the library remembers the run as its selection, so it can
    /// be the run that opens at the next launch.
    func importFile(
        from url: URL, skipsDuplicates: Bool, reviewsSessions: Bool = true, selectsRun: Bool = true
    ) async -> FileImportOutcome {
        guard let importService, let storeActor else { return .cancelled }
        // Only FIT containers are scanned for multiple sessions. GPX, TCX, and
        // JSON always take the direct path.
        if url.pathExtension.lowercased() == "fit" {
            switch await presentFITSessionReview(from: url, opensScreen: reviewsSessions) {
            case .presented: return .reviewing
            case .needed:
                return .failed(studioLocalized(
                    "'\(url.lastPathComponent)' holds several runs. Import it in RunPlay Studio with File > Import File…."
                ))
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
            // Correct elevation before the save, so the saved workout
            // is final; a correction that cannot finish keeps the import.
            workout = try await ElevationCorrectionModel.correctImportedElevation(
                of: workout,
                with: elevationCorrection.demImportCorrection
            )
            try Task.checkCancellation()
            do {
                try await storeActor.addWorkout(workout, select: selectsRun)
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

    /// Wording for the parse-level failures. Returns nil for
    /// `.unsupportedFormat` and `.fileNotFound`, which `importErrorMessage`
    /// words itself.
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
