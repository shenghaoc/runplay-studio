import Foundation

/// Persists workouts and the manifest of a local library.
///
/// All implementations must be platform-neutral (no SwiftUI, AppKit, etc.)
/// so tests can run on Linux and in CI without macOS frameworks.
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
