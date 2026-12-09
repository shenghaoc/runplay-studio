import Foundation

/// The route-group passes and manual route controls of the workout library.
///
/// The Routes workspace depends on this role instead of the whole store
/// actor. Callers pass every policy explicitly.
public protocol WorkoutRouteGroupStoring: Sendable {
    func assignRouteGroups(
        for workoutIDs: [UUID],
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)?
    ) async throws -> WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult
    func backfillRouteGroupAssignments(
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)?
    ) async throws -> WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult
    func reclusterRouteGroups(
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)?
    ) async throws -> WorkoutLibraryStoreActor.RouteGroupReclusterPassResult
    func renameRouteGroup(id: UUID, name: String?) async throws
    func mergeRouteGroups(sourceID: UUID, into targetID: UUID) async throws
    func removeWorkoutFromRouteGroup(workoutID: UUID) async throws
    func pinRouteGroupRepresentative(groupID: UUID, workoutID: UUID) async throws
    func organizationSnapshot() async -> WorkoutLibraryOrganizationSnapshot?
}

extension WorkoutLibraryStoreActor: WorkoutRouteGroupStoring {}
