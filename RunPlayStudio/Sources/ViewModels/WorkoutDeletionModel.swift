import Foundation
import RunPlayCore

/// Deletes workouts from the persisted library and classifies the result.
///
/// The manifest transaction runs off the main actor. The caller updates its
/// in-memory state from the outcome, so the UI changes only after the
/// logical deletion commits.
@MainActor
final class WorkoutDeletionModel {
    enum Outcome: Equatable {
        /// The deletion committed.
        case deleted
        /// The manifest committed but the workout file is orphaned.
        case deletedWithWarning(String)
        /// The manifest transaction failed; nothing changed.
        case failed(String)
    }

    private let store: (any WorkoutLibraryDeleting)?

    init(store: (any WorkoutLibraryDeleting)?) {
        self.store = store
    }

    /// Whether deletions persist. Without a store only memory changes.
    var persists: Bool {
        store != nil
    }

    func delete(workoutID: UUID, newSelectedID: UUID?) async -> Outcome {
        guard let store else { return .deleted }
        do {
            // The actor handles the manifest transaction. The result is
            // ignored: the UI-level selection snapshot is authoritative for
            // display, because the manifest may disagree if selection
            // persistence was pending or failed.
            _ = try await store.deleteWorkout(id: workoutID, newSelectedID: newSelectedID)
            return .deleted
        } catch let storeError as WorkoutLibraryStoreError {
            return .deletedWithWarning(storeError.localizedDescription)
        } catch {
            return .failed(
                studioLocalized("Could not delete workout; no changes were made: \(error.localizedDescription)")
            )
        }
    }
}
