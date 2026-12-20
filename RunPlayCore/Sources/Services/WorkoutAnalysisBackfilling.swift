import Foundation

/// The library-wide personal-records backfill.
public protocol PersonalRecordsBackfilling: Sendable {
    func backfillPersonalRecords(
        policy: RouteQualityPolicy,
        progress: (@Sendable (WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate) -> Void)?
    ) async -> WorkoutLibraryStoreActor.PersonalRecordsBackfillResult
}

extension WorkoutLibraryStoreActor: PersonalRecordsBackfilling {}
