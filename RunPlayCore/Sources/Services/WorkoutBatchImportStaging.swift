import Foundation

/// The staged batch-import transaction of a workout library: begin a batch,
/// stage workouts in it, then commit or roll it back.
///
/// A batch importer needs only these four operations, not the whole
/// `WorkoutLibraryStoreActor`.
public protocol WorkoutBatchImportStaging: Sendable {
    /// Begin a staged batch import transaction.
    func beginBatchImport() async throws -> WorkoutLibraryBatchToken

    /// Stage a normalized workout snapshot. Does not modify the manifest.
    func stageWorkout(_ workout: RunWorkout, in batch: WorkoutLibraryBatchToken) async throws

    /// Atomically commit all staged workouts in this batch, returning the
    /// committed IDs in stage order.
    @discardableResult
    func commitBatchImport(
        _ batch: WorkoutLibraryBatchToken,
        selectedWorkoutID: UUID?
    ) async throws -> [UUID]

    /// Discard staging for a batch without modifying the library.
    func rollbackBatchImport(_ batch: WorkoutLibraryBatchToken) async
}

extension WorkoutLibraryStoreActor: WorkoutBatchImportStaging {}
