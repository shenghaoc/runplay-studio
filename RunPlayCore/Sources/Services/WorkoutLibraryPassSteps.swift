import Foundation

/// The per-workout computes of `WorkoutLibraryStoreActor`'s library passes
/// (personal records and DEM elevation). Pure value work: the actor loads each
/// workout, calls one step, and saves the result, in that order.
enum WorkoutLibraryPassSteps {

    /// What one step did to a workout.
    enum Outcome {
        /// The workout was left as it was; nothing is saved.
        case skipped
        /// The workout changed and must be saved.
        case changed
    }

    /// Detects personal-record windows for a workout whose snapshot predates
    /// record computation. A workout that already carries records is skipped.
    /// Throws `CancellationError` when the calling task is cancelled.
    static func personalRecords(
        _ workout: inout RunWorkout,
        policy: RouteQualityPolicy
    ) throws -> Outcome {
        if workout.personalRecords != nil {
            return .skipped
        }
        let elevationProfile = ElevationProfile(
            routePoints: workout.routePoints,
            policy: policy
        )
        let context = WorkoutAnalysisContext(
            routePoints: workout.routePoints,
            elevationProfile: elevationProfile,
            movementProfile: nil,
            standaloneHeartRateSamples: workout.heartRateSourceSeries
        )
        let detection = try SegmentDetector.detectSegmentsAndPersonalRecords(
            from: workout,
            context: context,
            policy: policy,
            isCancelled: { Task.isCancelled }
        )
        workout.personalRecords = WorkoutPersonalRecords(
            windows: detection.records
        )
        return .changed
    }

    /// Corrects a workout's elevation with `source` when a pass with its tile
    /// set could change it. A workout without a route, or one that
    /// `shouldRecorrect(with:)` rules out, is skipped, and so is a re-check that changes nothing but the
    /// correction date. Throws `CancellationError` when the calling task is
    /// cancelled.
    static func demElevation(
        _ workout: inout RunWorkout,
        source: any DEMTileSource,
        tileSet: DEMTileSetIdentity,
        corrector: DEMElevationCorrector
    ) throws -> Outcome {
        guard workout.hasRoute else { return .skipped }
        if let record = workout.demElevationCorrection, !record.shouldRecorrect(with: tileSet) {
            return .skipped
        }
        let previousRecord = workout.demElevationCorrection
        let previousPoints = workout.routePoints
        try corrector.correct(&workout, using: source, isCancelled: { Task.isCancelled })
        if var unchanged = previousRecord, let record = workout.demElevationCorrection {
            unchanged.correctedAt = record.correctedAt
            if unchanged == record, workout.routePoints == previousPoints {
                return .skipped
            }
        }
        return .changed
    }
}
