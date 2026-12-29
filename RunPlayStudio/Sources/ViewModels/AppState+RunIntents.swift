import Foundation
import RunPlayCore

/// What Shortcuts and Spotlight ask of the library (`RunEntityQuery`,
/// `OpenRunIntent`). The system may ask before the window has loaded the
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
