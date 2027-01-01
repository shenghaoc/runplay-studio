import Foundation
import RunPlayCore

/// What Shortcuts and Spotlight ask of the library (`RunEntityQuery`,
/// `OpenRunIntent`, `ImportRunIntent`). The system may ask before the window has loaded the
/// library, so each entry point loads it first.
extension AppState {
    /// The persisted library's runs, newest first; never a bundled demo.
    func libraryRuns() async -> [RunEntity] {
        await startOnce()
        let tagIDs = Dictionary(workoutLibrary.entries.map { ($0.id, $0.tagIDs) }, uniquingKeysWith: { first, _ in first })
        let tags = libraryOrganization.tags
        return RunEntity.libraryRuns(workouts: workouts, libraryWorkoutIDs: libraryWorkoutIDs) { workout in
            let ids = tagIDs[workout.id] ?? []
            return RunEntity(workout, tagNames: tags.filter { ids.contains($0.id) }.map(\.name))
        }
    }

    /// Import run files for a shortcut, and return the new runs in file order.
    ///
    /// Nothing opens on screen, and the selection stays. A run that is in the
    /// library already is left out. Every file is tried before a failure is
    /// thrown, unless the app stays busy for `patience`: the files after that
    /// are not tried.
    ///
    /// - Parameter rejected: Why other files of the shortcut could not be
    ///   passed on, one line each. They count as failures.
    /// - Throws: `RunIntentError.appIsBusy` when the app was busy before any
    ///   file was handled, or `RunFilesImportError` that names each file that
    ///   was not imported.
    func importRunsFromOutside(
        _ files: [RunFile], rejected: [String] = [], patience: Duration = .seconds(20)
    ) async throws -> [RunEntity] {
        await startOnce()
        var importedIDs: [UUID] = []
        var failures: [String] = []
        for (index, file) in files.enumerated() {
            do {
                try await imports.waitUntilFileCanBeImported(for: patience)
            } catch RunIntentError.appIsBusy where index > 0 || !rejected.isEmpty {
                let reason = String(localized: RunIntentError.appIsBusy.localizedStringResource)
                failures.append(RunFilesImportError.failure(of: file.name, reason: reason))
                failures += files[(index + 1)...].map {
                    studioLocalized("\($0.name): not tried, because RunPlay Studio was busy.")
                }
                break
            }
            switch await imports.importFile(
                from: file.url, skipsDuplicates: true, reviewsSessions: false, selectsRun: false
            ) {
            case .imported(let workout):
                importedIDs.append(workout.id)
            case .duplicate, .reviewing:
                break
            case .cancelled:
                throw CancellationError()
            case .failed(let message):
                failures.append(RunFilesImportError.failure(of: file.name, reason: message))
            }
        }
        failures += rejected
        guard failures.isEmpty else {
            throw RunFilesImportError(failures: failures, importedCount: importedIDs.count)
        }
        let runs = Dictionary(await libraryRuns().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return importedIDs.compactMap { runs[$0] }
    }

    /// Open a library run on a request from outside the window, and select it.
    ///
    /// - Throws: `RunIntentError` when the run is gone, when the app cannot
    ///   change the selection now, or when the run cannot be read.
    func openRunFromOutside(id: UUID) async throws(RunIntentError) {
        // Counted before the wait: the window's startup must not then restore
        // the selection of the last session over this one.
        outsideOpenRequestCount += 1
        await startOnce()
        do throws(RunIntentError) {
            try await openLibraryRun(id: id)
        } catch {
            outsideOpenRequestCount -= 1
            await restoreSkippedSelection()
            throw error
        }
    }

    private func openLibraryRun(id: UUID) async throws(RunIntentError) {
        guard libraryWorkoutIDs.contains(id), workout(id: id) != nil else {
            throw .runNotInLibrary
        }
        guard canImportOpenedFile else {
            // The alert on screen can be about this run: startup opens the
            // library's selected run.
            throw failedOpeningWorkoutID == id ? .runCouldNotBeOpened : .appIsBusy
        }
        await openWorkoutAndWait(id: id, persistSelection: true)
        guard selectedWorkout?.id == id else {
            throw .runCouldNotBeOpened
        }
    }
}
