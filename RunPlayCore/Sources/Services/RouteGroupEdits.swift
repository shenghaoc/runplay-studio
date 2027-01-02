import Foundation

/// What a merge of two route groups changed: enough to take it back.
public struct RouteGroupMerge: Hashable, Sendable {
    /// The merged-away group, as it was.
    let source: WorkoutRouteGroup
    /// Where the merged-away group stood in the library's list.
    let sourceIndex: Int
    let targetID: UUID
    /// The workouts that moved to the target.
    let movedWorkoutIDs: Set<UUID>
    /// The saved collections whose route filter moved to the target.
    let redirectedCollectionIDs: Set<UUID>
    /// The target's representative before and after the merge.
    let targetSummaryBefore: WorkoutRouteGroupSummary?
    let targetSummaryAfter: WorkoutRouteGroupSummary?
}

/// What the removal of a workout from its route group changed: enough to
/// take it back.
public struct RouteGroupRemoval: Hashable, Sendable {
    /// The workout's record before the removal.
    let assignment: WorkoutRouteGroupAssignment
    /// The group before the removal, and where it stood in the library's list.
    let group: WorkoutRouteGroup
    let groupIndex: Int
    /// The group's representative after the removal, `nil` when the removal
    /// emptied the group and so deleted it.
    let summaryAfter: WorkoutRouteGroupSummary?
}

extension WorkoutLibraryStateEdits {
    /// Takes a merge back. Changes made since then stay: a new name of the
    /// target, a run that joined it, a collection that was edited or deleted.
    /// Throws, and changes nothing, when the library no longer holds what the
    /// merge left. `bestSummary` loads the remaining members' snapshots when
    /// the target's representative leaves it.
    static func undoRouteGroupMerge(
        _ merge: RouteGroupMerge,
        in state: inout WorkoutLibraryState,
        bestSummary: (_ workoutIDs: [UUID], _ state: WorkoutLibraryState) -> WorkoutRouteGroupSummary?
    ) throws {
        guard let targetIndex = state.routeGroups.firstIndex(where: { $0.id == merge.targetID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(merge.targetID)
        }
        let movedIndices = state.routeGroupAssignments.indices.filter { index in
            let assignment = state.routeGroupAssignments[index]
            return assignment.groupID == merge.targetID && merge.movedWorkoutIDs.contains(assignment.workoutID)
        }
        guard !state.routeGroups.contains(where: { $0.id == merge.source.id }),
              movedIndices.count == merge.movedWorkoutIDs.count else {
            throw changedSinceEdit
        }

        for index in movedIndices {
            let assignment = state.routeGroupAssignments[index]
            state.routeGroupAssignments[index] = WorkoutRouteGroupAssignment(
                workoutID: assignment.workoutID,
                groupID: merge.source.id,
                removedByUser: assignment.removedByUser
            )
        }
        for index in state.smartCollections.indices
        where merge.redirectedCollectionIDs.contains(state.smartCollections[index].id)
            && state.smartCollections[index].query.filter.route == .group(merge.targetID) {
            state.smartCollections[index].query.filter.route = .group(merge.source.id)
        }
        let current = state.routeGroups[targetIndex].representativeSummary
        var restored = representative(
            before: merge.targetSummaryBefore,
            after: merge.targetSummaryAfter,
            current: current,
            leaving: merge.movedWorkoutIDs
        )
        // A run that joined since was ranked against the representative that
        // leaves now, so it can outrank the earlier one.
        if let current, merge.movedWorkoutIDs.contains(current.workoutID), let earlier = restored,
           let best = bestSummary(state.routeGroupMemberIDs(groupID: merge.targetID), state),
           best.ranksAbove(earlier) {
            restored = best
        }
        state.routeGroups[targetIndex].representativeSummary = restored
        state.routeGroups.insert(merge.source, at: min(merge.sourceIndex, state.routeGroups.count))
    }

    /// Puts a removed workout back on its route, and brings the route back
    /// when the removal emptied it. Throws, and changes nothing, when the
    /// library no longer holds what the removal left.
    static func undoRouteGroupRemoval(_ removal: RouteGroupRemoval, in state: inout WorkoutLibraryState) throws {
        guard let current = state.routeGroupAssignment(forWorkoutID: removal.assignment.workoutID),
              current.groupID == nil, current.removedByUser else {
            throw changedSinceEdit
        }
        if let index = state.routeGroups.firstIndex(where: { $0.id == removal.group.id }) {
            state.routeGroups[index].representativeSummary = representative(
                before: removal.group.representativeSummary,
                after: removal.summaryAfter,
                current: state.routeGroups[index].representativeSummary,
                leaving: []
            )
        } else {
            state.routeGroups.insert(removal.group, at: min(removal.groupIndex, state.routeGroups.count))
        }
        state.setRouteGroupAssignment(removal.assignment)
    }

    /// A group's representative when an edit is taken back: the earlier one,
    /// unless a run that joined since the edit now represents the group and
    /// outranks it.
    private static func representative(
        before: WorkoutRouteGroupSummary?,
        after: WorkoutRouteGroupSummary?,
        current: WorkoutRouteGroupSummary?,
        leaving: Set<UUID>
    ) -> WorkoutRouteGroupSummary? {
        guard let current, current != after, !leaving.contains(current.workoutID) else { return before }
        guard let before, !current.ranksAbove(before) else { return current }
        return before
    }

    private static var changedSinceEdit: WorkoutLibraryStoreError {
        .invalidRouteGroup(coreLocalized("The route has changed since then."))
    }
}
