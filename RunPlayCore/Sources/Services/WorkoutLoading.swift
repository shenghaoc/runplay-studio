import Foundation

/// Reading full workouts, with their route points, from the library.
///
/// The application keeps a `WorkoutSummary` per workout and loads the rest
/// through this role when a view needs it.
public protocol WorkoutLoading: Sendable {
    /// The workout as the library shows it: one from an older build whose
    /// upgrade could not be saved is upgraded again.
    func loadWorkout(id: UUID) async throws -> RunWorkout

    /// The workouts with these IDs, in the order of `ids`. Throws the first
    /// failure in that order; a partial result is never returned.
    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout]
}

extension WorkoutLibraryStoreActor: WorkoutLoading {}
