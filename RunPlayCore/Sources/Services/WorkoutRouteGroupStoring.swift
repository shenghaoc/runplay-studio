import Foundation

/// The route-group passes and manual route controls of the workout library.
///
/// The Routes workspace depends on this role instead of the whole store
/// actor. Callers pass every policy explicitly.
public protocol WorkoutRouteGroupStoring: Sendable {
    func assignRouteGroups(
        for workoutIDs: [UUID],
        policy: RouteGroupingPolicy
    ) async throws -> WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult
    func backfillRouteGroupAssignments(
        policy: RouteGroupingPolicy
    ) async throws -> WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult
    func renameRouteGroup(id: UUID, name: String?) async throws
    func mergeRouteGroups(sourceID: UUID, into targetID: UUID) async throws -> RouteGroupMerge
    func undoRouteGroupMerge(_ merge: RouteGroupMerge) async throws
    func removeWorkoutFromRouteGroup(workoutID: UUID) async throws -> RouteGroupRemoval?
    func undoRouteGroupRemoval(_ removal: RouteGroupRemoval) async throws
    func organizationSnapshot() async -> WorkoutLibraryOrganizationSnapshot?
}

extension WorkoutLibraryStoreActor: WorkoutRouteGroupStoring {}
