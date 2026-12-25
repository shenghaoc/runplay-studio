import Foundation
import RunPlayCore

/// What Shortcuts and Spotlight ask of the library (`RunEntityQuery`,
/// `OpenRunIntent`). The system may ask before the window has loaded the
/// library, so each entry point loads it first.
extension AppState {
    /// The persisted library's runs, newest first; never a bundled demo.
    func libraryRuns() async -> [RunEntity] {
        await startOnce()
        return RunEntity.libraryRuns(workouts: workouts, libraryWorkoutIDs: libraryWorkoutIDs)
    }

    /// Open a library run on a request from outside the window, and select it.
    ///
    /// - Throws: `RunIntentError` when the run is gone, when the app cannot
    ///   change the selection now, or when the run cannot be read.
    func openRunFromOutside(id: UUID) async throws(RunIntentError) {
        // Set before the wait: the window's startup must not then restore the
        // selection of the last session over this one.
        hasOutsideOpenRequest = true
        await startOnce()
        guard libraryWorkoutIDs.contains(id), workout(id: id) != nil else {
            throw .runNotInLibrary
        }
        guard canImportOpenedFile else {
            throw .appIsBusy
        }
        await openWorkoutAndWait(id: id, persistSelection: true)
        guard selectedWorkout?.id == id else {
            throw .runCouldNotBeOpened
        }
    }
}
