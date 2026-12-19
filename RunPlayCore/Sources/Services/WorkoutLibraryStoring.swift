import Foundation

/// Persists workouts and the manifest of a local library.
///
/// Implementations use no UI framework (no SwiftUI, AppKit, etc.), so Core
/// tests run them directly.
public protocol WorkoutLibraryPersisting: Sendable {
    /// Load the persisted library manifest.
    func loadManifest() throws -> WorkoutLibraryManifest

    /// Save (or overwrite) the manifest atomically.
    func saveManifest(_ manifest: WorkoutLibraryManifest) throws

    /// Load a single persisted workout by ID.
    func loadWorkout(id: UUID) throws -> RunWorkout

    /// Persist a complete workout snapshot.
    func saveWorkout(_ workout: RunWorkout) throws

    /// Delete a persisted workout file.
    func deleteWorkout(id: UUID) throws

    /// Whether a persisted workout file exists for the given ID.
    func workoutExists(id: UUID) -> Bool

    /// The part of `saveWorkout` that may run concurrently with other
    /// prepares: checks and encoding, with no write. The result is valid only
    /// while the workout's file is unchanged.
    func prepareWorkoutSave(_ workout: RunWorkout) throws -> PreparedWorkoutSave

    /// Write a prepared save. The caller serializes commits with every other
    /// write, and commits a save only while the workout's file is unchanged
    /// since it was prepared.
    func commitPreparedWorkoutSave(_ save: PreparedWorkoutSave) throws
}

/// A workout save whose checks and encoding are done, ready to write.
public struct PreparedWorkoutSave: Sendable {
    /// The workout the save writes.
    public let workoutID: UUID
    let workout: RunWorkout?
    let encoded: Data?

    /// A save that `commitPreparedWorkoutSave` completes with `saveWorkout`.
    public init(workout: RunWorkout) {
        workoutID = workout.id
        self.workout = workout
        encoded = nil
    }

    init(workoutID: UUID, encoded: Data) {
        self.workoutID = workoutID
        workout = nil
        self.encoded = encoded
    }
}

extension WorkoutLibraryPersisting {
    /// Defers all the work to `commitPreparedWorkoutSave`.
    public func prepareWorkoutSave(_ workout: RunWorkout) throws -> PreparedWorkoutSave {
        PreparedWorkoutSave(workout: workout)
    }

    /// Saves the workout a default prepare kept.
    public func commitPreparedWorkoutSave(_ save: PreparedWorkoutSave) throws {
        guard let workout = save.workout else {
            preconditionFailure("A save prepared by another store type")
        }
        try saveWorkout(workout)
    }
}

/// Stages a batch import's workout snapshots outside the library until the
/// batch commits.
///
/// A store that conforms to this as well as `WorkoutLibraryPersisting` backs
/// a `WorkoutLibraryStoreActor` through `init(store:)`, whose batch import
/// stages through it. A store with the persistence role alone backs the actor
/// through `init(persistenceOnlyStore:)`; that actor's batch import throws at
/// the first staged workout, and there is no staging to remove or recover.
///
/// Migration: the four requirements below were requirements of
/// `WorkoutLibraryStoring`, with default implementations. A store that
/// implemented staging under `WorkoutLibraryStoring` keeps its methods and
/// must now declare conformance to `WorkoutBatchStaging` as well. Without the
/// conformance it no longer satisfies `WorkoutLibraryStoreActor.init(store:)`,
/// which is where the compiler reports it.
public protocol WorkoutBatchStaging: Sendable {
    /// Stage a workout snapshot under a private batch directory (not visible in library).
    func stageWorkout(_ workout: RunWorkout, batchID: UUID) throws

    /// Move staged snapshots to final workout paths (does not update manifest).
    func promoteStagedWorkouts(ids: [UUID], batchID: UUID) throws

    /// Remove a staging directory for a batch.
    func removeStaging(batchID: UUID) throws

    /// Remove all stale staging directories (startup recovery).
    func cleanupStaleStaging() throws
}

/// The persistence role alone, under the name the store protocol had before
/// it was split into `WorkoutLibraryPersisting` and `WorkoutBatchStaging`.
///
/// This conformance alone does not stage batch imports:
/// `WorkoutLibraryStoreActor.init(store:)` requires `WorkoutBatchStaging` as
/// well, and a store with this role alone goes through
/// `init(persistenceOnlyStore:)`.
public typealias WorkoutLibraryStoring = WorkoutLibraryPersisting
