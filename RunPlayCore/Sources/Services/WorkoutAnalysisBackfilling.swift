import Foundation

/// The library-wide personal-records backfill.
public protocol PersonalRecordsBackfilling: Sendable {
    func backfillPersonalRecords(
        policy: RouteQualityPolicy,
        progress: (@Sendable (WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate) -> Void)?
    ) async -> WorkoutLibraryStoreActor.PersonalRecordsBackfillResult
}

/// The library-wide training-load backfill and recompute pass.
public protocol TrainingLoadBackfilling: Sendable {
    func backfillTrainingLoad(
        profile: AthleteProfile,
        referenceYear: Int,
        progress: (@Sendable (WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate) -> Void)?
    ) async -> WorkoutLibraryStoreActor.TrainingLoadBackfillResult
}

extension WorkoutLibraryStoreActor: PersonalRecordsBackfilling {}
extension WorkoutLibraryStoreActor: TrainingLoadBackfilling {}
