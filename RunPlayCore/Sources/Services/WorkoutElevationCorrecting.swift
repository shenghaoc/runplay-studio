import Foundation

/// DEM elevation correction of stored library workouts.
///
/// The elevation model depends on this role instead of the whole store
/// actor. Callers pass the corrector explicitly.
public protocol WorkoutElevationCorrecting: Sendable {
    func correctElevation(
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector,
        progress: (@Sendable (WorkoutLibraryStoreActor.DEMElevationPassUpdate) -> Void)?
    ) async -> WorkoutLibraryStoreActor.DEMElevationPassResult
    func correctElevation(
        ofWorkout workoutID: UUID,
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector
    ) async throws -> RunWorkout
    func setUsesRecordedElevation(
        _ usesRecorded: Bool,
        ofWorkout workoutID: UUID,
        source: (any DEMTileSource)?,
        corrector: DEMElevationCorrector
    ) async throws -> RunWorkout
}

extension WorkoutLibraryStoreActor: WorkoutElevationCorrecting {}
