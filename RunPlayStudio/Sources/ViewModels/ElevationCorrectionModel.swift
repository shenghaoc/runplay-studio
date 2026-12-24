import Foundation
import Observation
import Synchronization
import RunPlayCore

/// Whether the chosen DEM tile folder is open for reading.
enum DEMFolderStatus: Equatable {
    case notChosen
    case ready
    /// Chosen but not openable now: moved, deleted, or on an unmounted volume.
    case unavailable(String)
}

/// Settings-scene progress for the library-wide elevation pass.
enum DEMCorrectionPassState: Equatable {
    case idle
    case running(completedCount: Int, totalCount: Int, currentWorkoutName: String)
    /// The pass ended; the message totals what it did.
    case finished(String)
}

/// The result of the last Workout ▸ Correct Elevation, for the detail view
/// of the run it corrected.
struct SingleRunElevationStatus: Equatable {
    let workoutID: UUID
    /// The same sentence VoiceOver announces
    /// (`DEMElevationCorrection.importSummary`).
    let message: String
}

/// What the elevation model needs from the application state.
protocol ElevationCorrectionHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var hasPersistedLibrary: Bool { get }
    var libraryWorkoutIDs: Set<UUID> { get }
    func canEditLibraryMetadata(_ workout: RunWorkout) -> Bool
    /// Replace one in-memory workout without rebuilding the library index.
    /// `isSaved` is false when the workout is newer than the library's copy.
    func replaceInMemoryWorkout(_ workout: RunWorkout, isSaved: Bool)
    func forgetAnalysisContext(for workoutID: UUID)
    /// Apply runs whose elevation changed to everything that shows elevation.
    func applyElevationChanges(_ changed: [RunWorkout])
    /// Show the runs a library pass corrected, each already replaced in memory.
    func finishElevationPass(correctedIDs: Set<UUID>) async
    func presentError(_ message: String)
}

/// DEM elevation correction: the tile folder, correcting new imports, the
/// manual library pass, and one-run corrections.
@Observable
final class ElevationCorrectionModel {
    /// DEM tile folder and import setting (Settings → Elevation). Loaded once
    /// at startup; changed only through this model.
    var demTileSettings = DEMTileSettings()
    /// Whether the chosen tile folder is open for reading.
    var demFolderStatus: DEMFolderStatus = .notChosen
    /// Settings-scene progress for the library-wide elevation pass.
    var demCorrectionPassState: DEMCorrectionPassState = .idle
    /// The result of the last one-run correction, until it is dismissed or a
    /// later correction, the library pass included, changes that run.
    private(set) var singleRunCorrectionStatus: SingleRunElevationStatus?
    /// The open tile folder; `nil` without a folder or when it cannot open.
    var demFolderAccess: DEMTileFolderAccess?
    /// Handle for the active library elevation pass.
    @ObservationIgnored
    var demCorrectionTask: Task<Void, Never>?

    @ObservationIgnored
    weak var host: (any ElevationCorrectionHost)?
    private let store: (any WorkoutElevationCorrecting)?
    private let demSettingsStore: (any DEMTileSettingsStoring)?
    private let announcementPolicy: AccessibilityAnnouncementPolicy

    init(
        store: (any WorkoutElevationCorrecting)?,
        settingsStore: (any DEMTileSettingsStoring)?,
        announcementPolicy: AccessibilityAnnouncementPolicy
    ) {
        self.store = store
        self.demSettingsStore = settingsStore
        self.announcementPolicy = announcementPolicy
        if let settingsStore {
            demTileSettings = settingsStore.loadOrDefault()
        }
    }

    deinit {
        demCorrectionTask?.cancel()
    }

    // MARK: - Tile folder

    /// Opens the folder saved in the settings, if any. Called at start and
    /// whenever the folder or its zoom changes. A refreshed bookmark (the
    /// folder moved) is saved back so the next launch opens it directly.
    func openDEMTileFolder() {
        demFolderAccess = nil
        guard let folder = demTileSettings.folder else {
            demFolderStatus = .notChosen
            return
        }
        do {
            let access = try DEMTileFolderAccess(folder: folder)
            demFolderAccess = access
            demFolderStatus = .ready
            if let refreshed = access.refreshedBookmark {
                var settings = demTileSettings
                settings.folder?.bookmark = refreshed
                saveDEMTileSettings(settings)
            }
        } catch {
            demFolderStatus = .unavailable(
                studioLocalized("The tile folder “\(folder.displayName)” could not be opened. If it moved, choose it again.")
            )
        }
    }

    /// Adopts a folder chosen in Settings: scans it for Terrarium tiles, saves
    /// it, and opens it. Returns a message to show when it cannot be used.
    @discardableResult
    func chooseDEMTileFolder(at url: URL) -> String? {
        let described: DEMTileFolder?
        do {
            described = try DEMTileFolderAccess.describeFolder(at: url)
        } catch {
            return studioLocalized("RunPlay Studio could not keep access to that folder.")
        }
        guard let folder = described else {
            return studioLocalized("No Terrarium PNG tiles were found. The folder should hold z/x/y.png tiles, such as 13/4265/2903.png.")
        }
        var settings = demTileSettings
        settings.folder = folder
        saveDEMTileSettings(settings)
        openDEMTileFolder()
        return nil
    }

    /// Stops using the tile folder. Corrections already made stay until a
    /// run's elevation is corrected again or set back to recorded altitude.
    func forgetDEMTileFolder() {
        var settings = demTileSettings
        settings.folder = nil
        saveDEMTileSettings(settings)
        openDEMTileFolder()
    }

    /// Reads the folder at another of its zooms. Returns a message when that
    /// zoom has no readable tile.
    @discardableResult
    func setDEMTileZoom(_ zoom: Int) -> String? {
        guard var folder = demTileSettings.folder, zoom != folder.zoom,
              folder.availableZooms.contains(zoom),
              let access = demFolderAccess
        else {
            return nil
        }
        guard let tileSize = TerrariumTileDirectory.tileSize(in: access.directory.rootURL, zoom: zoom) else {
            return studioLocalized("No readable Terrarium tile was found at zoom \(zoom).")
        }
        folder.zoom = zoom
        folder.tileSize = tileSize
        var settings = demTileSettings
        settings.folder = folder
        saveDEMTileSettings(settings)
        openDEMTileFolder()
        return nil
    }

    func setDEMCorrectsNewImports(_ correctsNewImports: Bool) {
        var settings = demTileSettings
        settings.correctsNewImports = correctsNewImports
        saveDEMTileSettings(settings)
    }

    private func saveDEMTileSettings(_ settings: DEMTileSettings) {
        demTileSettings = settings
        guard let demSettingsStore else { return }
        do {
            try demSettingsStore.save(settings)
        } catch {
            host?.presentError(studioLocalized("Elevation settings could not be saved: \(error.localizedDescription)"))
        }
    }

    // MARK: - New imports

    /// The correction new imports get; `nil` without a folder, with "Correct
    /// new imports" off, or while the folder cannot be opened.
    var demImportCorrection: DEMImportElevationCorrection? {
        guard demTileSettings.correctsImports, let access = demFolderAccess else { return nil }
        return DEMImportElevationCorrection(source: access.directory)
    }

    /// Corrects one freshly imported workout off the main actor. A correction
    /// that cannot finish returns the workout as imported.
    nonisolated static func correctImportedElevation(
        of workout: RunWorkout,
        with correction: DEMImportElevationCorrection?
    ) async throws -> RunWorkout {
        guard let correction else { return workout }
        let task = Task.detached(name: "correctElevation", priority: .userInitiated) { () throws -> RunWorkout in
            var corrected = workout
            try correction.apply(to: &corrected, isCancelled: { Task.isCancelled })
            return corrected
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Library pass

    /// Library runs not yet tried with the current tile set; opted-out runs and
    /// runs without a route are not counted.
    var demUncorrectedCount: Int {
        guard let tileSet = demTileSettings.tileSet, let host else { return 0 }
        let libraryWorkoutIDs = host.libraryWorkoutIDs
        return host.workouts.count { workout in
            guard libraryWorkoutIDs.contains(workout.id), workout.pointCount > 0 else { return false }
            guard let record = workout.demElevationCorrection else { return true }
            return record.outcome != .optedOut && record.tileSet != tileSet
        }
    }

    /// Corrects every library run a pass could change. Explicit and
    /// user-triggered only; runs over the resumable store-actor pass, applies
    /// each corrected run in memory as it arrives, and refreshes the views
    /// that show elevation once at the end.
    func correctLibraryElevation() {
        guard demCorrectionTask == nil,
              let store,
              let host,
              host.hasPersistedLibrary,
              let access = demFolderAccess
        else {
            return
        }
        demCorrectionPassState = .running(completedCount: 0, totalCount: host.workouts.count, currentWorkoutName: "")
        // The pass fills the inbox synchronously, so draining it once more at
        // the end applies every corrected run however the hops are ordered.
        let inbox = ElevationPassInbox()
        let source = access.directory
        demCorrectionTask = Task(name: "correctElevationWithDEM") { [weak self] in
            let result = await store.correctElevation(using: source, corrector: DEMElevationCorrector()) { update in
                inbox.push(update)
                Task { @MainActor in self?.drainElevationPassInbox(inbox) }
            }
            await self?.finishDEMCorrectionPass(result, inbox: inbox)
        }
    }

    /// Stops the pass; corrected runs stay saved and the next pass resumes.
    func cancelDEMCorrectionPass() {
        demCorrectionTask?.cancel()
    }

    private func drainElevationPassInbox(_ inbox: ElevationPassInbox) {
        let drained = inbox.drain()
        if let progress = drained.progress, demCorrectionTask != nil {
            demCorrectionPassState = .running(
                completedCount: progress.completedCount,
                totalCount: progress.totalCount,
                currentWorkoutName: progress.currentWorkoutName ?? ""
            )
        }
        for (corrected, isSaved) in drained.workouts {
            host?.replaceInMemoryWorkout(corrected, isSaved: isSaved)
            host?.forgetAnalysisContext(for: corrected.id)
            clearSingleRunCorrectionStatus(for: corrected.id)
        }
    }

    private func finishDEMCorrectionPass(
        _ result: WorkoutLibraryStoreActor.DEMElevationPassResult,
        inbox: ElevationPassInbox
    ) async {
        drainElevationPassInbox(inbox)
        await host?.finishElevationPass(correctedIDs: inbox.correctedIDs)
        demCorrectionTask = nil
        let summary = Self.demCorrectionPassSummary(result)
        demCorrectionPassState = .finished(summary)
        announcementPolicy.handle(.elevationCorrectionFinished(summary: summary))
    }

    static func demCorrectionPassSummary(_ result: WorkoutLibraryStoreActor.DEMElevationPassResult) -> String {
        var sentences = [
            studioLocalized("Corrected \(result.correctedCount) runs; \(result.skippedCount) runs needed no change.")
        ]
        if result.keptRecordedCount > 0 {
            sentences.append(
                studioLocalized("\(result.keptRecordedCount) runs keep their recorded elevation, because the tiles could not correct them.")
            )
        }
        if result.failedCount > 0 {
            sentences.append(
                studioLocalized("\(result.failedCount) runs could not be corrected and keep their previous elevation.")
            )
        }
        if result.saveFailureCount > 0 {
            sentences.append(
                studioLocalized("\(result.saveFailureCount) runs could not be saved; the next pass retries them.")
            )
        }
        return sentences.joined(separator: " ")
    }

    // MARK: - One run

    /// Whether Workout ▸ Correct Elevation applies: a library run that has
    /// not chosen recorded elevation, an open tile folder, and no pass running.
    func canCorrectElevation(of workout: RunWorkout) -> Bool {
        host?.canEditLibraryMetadata(workout) == true
            && demFolderAccess != nil
            && demCorrectionTask == nil
            && !usesRecordedElevation(workout)
    }

    /// Whether Workout ▸ Use Recorded Elevation can change for this run.
    func canChooseRecordedElevation(for workout: RunWorkout) -> Bool {
        host?.canEditLibraryMetadata(workout) == true && demCorrectionTask == nil
    }

    func usesRecordedElevation(_ workout: RunWorkout) -> Bool {
        workout.demElevationCorrection?.outcome == .optedOut
    }

    /// Samples the tile folder for one run again, for example after adding
    /// tiles, and applies the result everywhere elevation shows.
    func correctElevation(of workout: RunWorkout) async {
        guard canCorrectElevation(of: workout), let store, let access = demFolderAccess else { return }
        do {
            let updated = try await store.correctElevation(
                ofWorkout: workout.id,
                using: access.directory,
                corrector: DEMElevationCorrector()
            )
            host?.applyElevationChanges([updated])
            let summary = updated.demElevationCorrection?.importSummary(
                recordedAltitudeSensor: updated.recordedAltitudeSensor
            )
            singleRunCorrectionStatus = summary.map {
                SingleRunElevationStatus(workoutID: updated.id, message: $0)
            }
            if let summary {
                announcementPolicy.handle(.elevationSourceChanged(message: summary))
            }
        } catch is CancellationError {
            return
        } catch {
            host?.presentError(studioLocalized("Elevation could not be corrected: \(error.localizedDescription)"))
        }
    }

    /// The last one-run correction's result for `workoutID`'s detail view,
    /// or `nil` when that run has none to show.
    func singleRunCorrectionMessage(for workoutID: UUID) -> String? {
        guard let status = singleRunCorrectionStatus, status.workoutID == workoutID else { return nil }
        return status.message
    }

    /// Hides the one-run correction result.
    func dismissSingleRunCorrectionStatus() {
        singleRunCorrectionStatus = nil
    }

    /// Drops the one-run result when `workoutID`'s elevation was changed
    /// after it, so the banner never describes a replaced result.
    private func clearSingleRunCorrectionStatus(for workoutID: UUID) {
        guard singleRunCorrectionStatus?.workoutID == workoutID else { return }
        singleRunCorrectionStatus = nil
    }

    /// Chooses recorded altitude for one run, or undoes that choice (the run
    /// is corrected again when a tile folder is open).
    func setUsesRecordedElevation(_ usesRecorded: Bool, for workout: RunWorkout) async {
        guard canChooseRecordedElevation(for: workout), let store else { return }
        do {
            let updated = try await store.setUsesRecordedElevation(
                usesRecorded,
                ofWorkout: workout.id,
                source: demFolderAccess?.directory,
                corrector: DEMElevationCorrector()
            )
            host?.applyElevationChanges([updated])
            clearSingleRunCorrectionStatus(for: updated.id)
            let message = usesRecorded
                ? studioLocalized("Using recorded elevation for this run.")
                : updated.demElevationCorrection?.importSummary(recordedAltitudeSensor: updated.recordedAltitudeSensor)
                    ?? studioLocalized("DEM correction is allowed for this run again.")
            announcementPolicy.handle(.elevationSourceChanged(message: message))
        } catch is CancellationError {
            return
        } catch {
            host?.presentError(studioLocalized("The elevation source could not be changed: \(error.localizedDescription)"))
        }
    }
}

/// Corrected runs and progress handed from the store-actor pass to the main
/// actor. Drained as updates arrive, so the library never holds two copies
/// of many runs at once.
nonisolated final class ElevationPassInbox: Sendable {
    private struct State {
        /// Each corrected run, and whether the library saved it.
        var pending: [(workout: RunWorkout, isSaved: Bool)] = []
        var latest: WorkoutLibraryStoreActor.DEMElevationPassUpdate?
        var corrected: Set<UUID> = []
    }

    private let state = Mutex(State())

    func push(_ update: WorkoutLibraryStoreActor.DEMElevationPassUpdate) {
        state.withLock { state in
            if let workout = update.correctedWorkout {
                state.pending.append((workout, update.isSaved))
                state.corrected.insert(workout.id)
            }
            state.latest = WorkoutLibraryStoreActor.DEMElevationPassUpdate(
                completedCount: update.completedCount,
                totalCount: update.totalCount,
                currentWorkoutName: update.currentWorkoutName,
                correctedWorkout: nil
            )
        }
    }

    func drain() -> (
        progress: WorkoutLibraryStoreActor.DEMElevationPassUpdate?,
        workouts: [(workout: RunWorkout, isSaved: Bool)]
    ) {
        state.withLock { state in
            defer { state.pending = [] }
            return (state.latest, state.pending)
        }
    }

    /// Every run corrected so far, drained or not.
    var correctedIDs: Set<UUID> {
        state.withLock { $0.corrected }
    }
}
