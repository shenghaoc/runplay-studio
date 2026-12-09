import Foundation

/// Deleting one workout from the library.
///
/// The deletion model depends on this role instead of the whole store actor.
public protocol WorkoutLibraryDeleting: Sendable {
    func deleteWorkout(id: UUID, newSelectedID: UUID?) async throws -> WorkoutLibraryStoreActor.DeleteResult
}

extension WorkoutLibraryStoreActor: WorkoutLibraryDeleting {}
