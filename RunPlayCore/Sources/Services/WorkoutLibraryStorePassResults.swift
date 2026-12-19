import Foundation

// The value types `WorkoutLibraryStoreActor`'s operations return or report.
// They carry no actor state; they live here so the actor's file holds only
// its operations.
extension WorkoutLibraryStoreActor {

    /// Result of a delete operation.
    public enum DeleteResult: Sendable {
        /// The workout was in the manifest and was the selected workout.
        case deletedSelected
        /// The workout was in the manifest but was not the selected workout.
        case deletedNonSelected
        /// The workout was not in the manifest (e.g. a bundled demo).
        case notInManifest
    }

    /// One backfill step, reported after each workout so callers can apply
    /// updated snapshots incrementally.
    public struct PersonalRecordsBackfillUpdate: Sendable, Equatable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String
        /// The freshly computed snapshot to apply in memory, or `nil` when
        /// this workout already carried records and was only counted.
        public let computedWorkout: RunWorkout?
        /// False when `computedWorkout` could not be written: it is newer than
        /// its file until a later pass saves it.
        public let isSaved: Bool

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String,
            computedWorkout: RunWorkout?,
            isSaved: Bool = true
        ) {
            self.isSaved = isSaved
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.computedWorkout = computedWorkout
        }
    }

    /// Final totals for one backfill pass.
    public struct PersonalRecordsBackfillResult: Sendable, Equatable {
        public let computedCount: Int
        public let skippedCount: Int
        /// Workouts an engine contract failure left without records. A
        /// cancelled pass never adds to this: cancellation ends the pass and
        /// returns the partial totals.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(
            computedCount: Int,
            skippedCount: Int,
            failedCount: Int,
            saveFailureCount: Int
        ) {
            self.computedCount = computedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

    /// One training-load backfill step, reported after each workout so
    /// callers can apply updated snapshots incrementally.
    public struct TrainingLoadBackfillUpdate: Sendable, Equatable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String
        /// The freshly computed snapshot to apply in memory, or `nil` when
        /// this workout already carried a current load and was only counted.
        public let computedWorkout: RunWorkout?
        /// False when `computedWorkout` could not be written: it is newer than
        /// its file until a later pass saves it.
        public let isSaved: Bool

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String,
            computedWorkout: RunWorkout?,
            isSaved: Bool = true
        ) {
            self.isSaved = isSaved
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.computedWorkout = computedWorkout
        }
    }

    /// Final totals for one training-load backfill pass.
    public struct TrainingLoadBackfillResult: Sendable, Equatable {
        public let computedCount: Int
        public let skippedCount: Int
        /// Workouts a compute failure left with their previous (or absent)
        /// load. A cancelled pass never adds to this.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(
            computedCount: Int,
            skippedCount: Int,
            failedCount: Int,
            saveFailureCount: Int
        ) {
            self.computedCount = computedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

    /// Progress for one DEM elevation pass over the library.
    public struct DEMElevationPassUpdate: Sendable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String?
        /// The corrected workout; `nil` when it was skipped.
        public let correctedWorkout: RunWorkout?
        /// False when `correctedWorkout` could not be written: it is newer
        /// than its file until a later pass saves it.
        public let isSaved: Bool

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String?,
            correctedWorkout: RunWorkout?,
            isSaved: Bool = true
        ) {
            self.isSaved = isSaved
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.correctedWorkout = correctedWorkout
        }
    }

    /// Final totals for one DEM elevation pass.
    public struct DEMElevationPassResult: Sendable, Equatable {
        /// Workouts corrected, whatever the outcome: applied, no coverage, or
        /// over the tile budget.
        public let correctedCount: Int
        /// Workouts left as they were: opted out, current for the tile set,
        /// or re-checked for new tiles without any change.
        public let skippedCount: Int
        /// Workouts that could not be loaded or corrected; they keep their
        /// previous elevation. A cancelled pass never adds to this.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(correctedCount: Int, skippedCount: Int, failedCount: Int, saveFailureCount: Int) {
            self.correctedCount = correctedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

    /// Final totals for one incremental route-group assignment pass.
    ///
    /// `groups` and `assignments` mirror the manifest state the pass
    /// persisted, after merging into the re-read snapshot. The counts are
    /// computed totals: they describe what the pass decided, not what the
    /// final write persisted. When writes interleave, `joinedCount` and
    /// `createdCount` can therefore exceed the records actually written. A
    /// workout the pass matched may have left the library, had its record
    /// re-decided (a removal, a merge, an overlapping pass), or lost its
    /// group while the pass was suspended; no record is written for it, but
    /// it is still counted. Persisted state is always right; the counts feed
    /// progress reporting only. There is deliberately no committed-count API.
    /// `testNewcomerFallsBackToBacklogWhenMergeTargetIsGoneByFinalWrite` in
    /// `RouteGroupingStoreActorTests` pins this: it reports one join while
    /// no record survives.
    public struct RouteGroupAssignmentPassResult: Sendable, Equatable {
        /// Complete group list after the pass.
        public let groups: [WorkoutRouteGroup]
        /// Complete assignment list after the pass (not just the new ones).
        public let assignments: [WorkoutRouteGroupAssignment]
        /// New workouts that joined an existing group (pass computation;
        /// not all may have been persisted — see the type discussion).
        public let joinedCount: Int
        /// New workouts that founded a new group (pass computation; not
        /// all may have been persisted — see the type discussion).
        public let createdCount: Int
        /// Workouts that could not be loaded in the pass's pre-await scan
        /// and stay unassigned.
        public let failedCount: Int

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment],
            joinedCount: Int,
            createdCount: Int,
            failedCount: Int
        ) {
            self.groups = groups
            self.assignments = assignments
            self.joinedCount = joinedCount
            self.createdCount = createdCount
            self.failedCount = failedCount
        }
    }

    /// Final totals for one full route-group re-cluster pass.
    public struct RouteGroupReclusterPassResult: Sendable, Equatable {
        public let groups: [WorkoutRouteGroup]
        public let assignments: [WorkoutRouteGroupAssignment]
        /// Workouts included in the pass.
        public let workoutCount: Int
        /// Workouts that could not be loaded and stay unassigned.
        public let failedCount: Int

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment],
            workoutCount: Int,
            failedCount: Int
        ) {
            self.groups = groups
            self.assignments = assignments
            self.workoutCount = workoutCount
            self.failedCount = failedCount
        }
    }
}
