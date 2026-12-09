import Foundation

/// Merges an incremental route-group assignment pass's output into the
/// manifest that `WorkoutLibraryStoreActor` re-reads after the pass. Pure
/// value work: the actor reads the manifest and the workout snapshots, owns
/// the merge journal, and writes the result.
enum RouteGroupPassMerge {

    /// Upserts the pass's groups into the re-read manifest: a group the
    /// re-read copy has keeps that copy's user intent, and a group only the
    /// pass created is appended.
    static func upsertPassGroups(
        _ passGroups: [WorkoutRouteGroup],
        passGroupsByID: [UUID: WorkoutRouteGroup],
        currentGroupIDs: Set<UUID>,
        preAwaitGroupsByID: [UUID: WorkoutRouteGroup],
        into current: inout WorkoutLibraryManifest
    ) {
        current.routeGroups = current.routeGroups.map { fresh in
            guard var passGroup = passGroupsByID[fresh.id] else { return fresh }
            passGroup.name = fresh.name
            passGroup.derivedName = fresh.derivedName
            passGroup.pinnedRepresentativeWorkoutID = fresh.pinnedRepresentativeWorkoutID
            if fresh.pinnedRepresentativeWorkoutID != nil {
                passGroup.representativeSummary = fresh.representativeSummary
            } else if let freshSummary = fresh.representativeSummary,
                      let preAwait = preAwaitGroupsByID[fresh.id],
                      preAwait.representativeSummary != freshSummary {
                // A writer changed this group's summary inside the window (a
                // merge into it re-ranked it against the source's). Keep the
                // higher-ranked of the two rather than overwriting the
                // re-read summary with the pass's pre-merge one (#200). A
                // summary that now points at a non-member is repaired by
                // `reconcileTransplantedRouteGroups` below.
                if let passSummary = passGroup.representativeSummary {
                    if !passSummary.ranksAbove(freshSummary) {
                        passGroup.representativeSummary = freshSummary
                    }
                } else {
                    passGroup.representativeSummary = freshSummary
                }
            }
            return passGroup
        }
        // Only groups the pass created (absent pre-await too) keep the
        // pass's copy as their sole description. A group that existed
        // pre-await and is gone from the re-read copy was removed by
        // another writer inside the window — a merge moved its members
        // away, or it emptied out — and must not be resurrected. A workout
        // the pass matched into a group merged away inside the window
        // follows the merge journal to the surviving merge target, where
        // the user put its siblings. Otherwise — the group emptied out, or
        // the journal chain ends at a group that is gone too — its record
        // references the missing group, which
        // `migrateToCurrentVersionIfNeeded()` drops to record absence — the
        // backlog marker — so the next pass re-matches it.
        var appendedGroupIDs = Set<UUID>()
        for group in passGroups
        where !currentGroupIDs.contains(group.id) && preAwaitGroupsByID[group.id] == nil {
            guard appendedGroupIDs.insert(group.id).inserted else { continue }
            current.routeGroups.append(group)
        }
    }

    /// Writes each pass assignment the re-read manifest has not re-decided
    /// at the current version, redirecting one whose group was merged away
    /// inside the window to the merge target. Returns the redirects.
    static func applyPassAssignments(
        _ assignments: [WorkoutRouteGroupAssignment],
        survivingIDs: Set<UUID>,
        currentGroupIDs: Set<UUID>,
        preAwaitGroupIDs: Set<UUID>,
        policy: RouteGroupingPolicy,
        mergeJournal: [UUID: UUID],
        into current: inout WorkoutLibraryManifest
    ) -> [UUID: UUID] {
        var redirectedTargetsBySourceID: [UUID: UUID] = [:]
        for var assignment in assignments {
            guard survivingIDs.contains(assignment.workoutID) else { continue }
            if let freshRecord = current.routeGroupAssignment(forWorkoutID: assignment.workoutID),
               freshRecord.algorithmVersion == policy.algorithmVersion {
                continue
            }
            if let groupID = assignment.groupID,
               !currentGroupIDs.contains(groupID),
               preAwaitGroupIDs.contains(groupID),
               let targetID = mergeTarget(
                   ofMergedAwayGroupID: groupID, among: currentGroupIDs, journal: mergeJournal
               ) {
                assignment = WorkoutRouteGroupAssignment(
                    workoutID: assignment.workoutID,
                    groupID: targetID,
                    algorithmVersion: assignment.algorithmVersion
                )
                redirectedTargetsBySourceID[groupID] = targetID
            }
            current.setRouteGroupAssignment(assignment)
        }
        return redirectedTargetsBySourceID
    }

    /// Lets a merge target adopt the summary a redirected newcomer brought
    /// from its merged-away source group.
    static func adoptRedirectedSummaries(
        _ redirectedTargetsBySourceID: [UUID: UUID],
        passGroupsByID: [UUID: WorkoutRouteGroup],
        into current: inout WorkoutLibraryManifest
    ) {
        // A redirected newcomer reaches the target the way it would have had
        // it joined the source before the merge: the target keeps its pin,
        // and an unpinned target adopts the pass's source summary — computed
        // over the source's members plus the newcomer — only when it
        // outranks the target's own, the same rule `mergeRouteGroups` uses.
        for (sourceID, targetID) in redirectedTargetsBySourceID {
            guard let sourceSummary = passGroupsByID[sourceID]?.representativeSummary,
                  let targetIndex = current.routeGroups.firstIndex(where: { $0.id == targetID }),
                  current.routeGroups[targetIndex].pinnedRepresentativeWorkoutID == nil,
                  let targetSummary = current.routeGroups[targetIndex].representativeSummary,
                  sourceSummary.ranksAbove(targetSummary)
            else { continue }
            current.routeGroups[targetIndex].representativeSummary = sourceSummary
        }
    }

    /// Follows the merge journal (`WorkoutLibraryStoreActor`'s
    /// `routeGroupMergeJournal`) from a group merged away inside an
    /// assignment pass's window to the first merge target still present in
    /// `presentGroupIDs`, through chained merges (A into B, then B into C).
    /// Returns `nil` when the group was not merged away — it emptied out —
    /// or the chain ends at a group that is gone too. Bounded by the
    /// journal size, so it terminates without trusting the chain to be
    /// acyclic.
    static func mergeTarget(
        ofMergedAwayGroupID groupID: UUID,
        among presentGroupIDs: Set<UUID>,
        journal: [UUID: UUID]
    ) -> UUID? {
        var candidate = groupID
        for _ in 0..<journal.count {
            guard let next = journal[candidate] else { return nil }
            if presentGroupIDs.contains(next) { return next }
            candidate = next
        }
        return nil
    }

    /// Reconciles route-group state transplanted from an assignment pass
    /// that ran across a suspension against the manifest's final
    /// assignment set: records of workouts that left the library are
    /// dropped, a group with no members left is removed, and a pin or
    /// cached representative summary referencing a workout that is not a
    /// member — deleted, or deliberately ungrouped while the pass was
    /// suspended — is repaired with `bestSummary` over the surviving
    /// members, the same primitives `deleteWorkout`'s repair path uses.
    static func reconcileTransplantedRouteGroups(
        in manifest: inout WorkoutLibraryManifest,
        bestSummary: (_ workoutIDs: [UUID], _ manifest: WorkoutLibraryManifest) -> WorkoutRouteGroupSummary?
    ) {
        let presentIDs = Set(manifest.workoutIDs)
        manifest.routeGroupAssignments.removeAll { !presentIDs.contains($0.workoutID) }
        var memberSetsByGroupID: [UUID: Set<UUID>] = [:]
        memberSetsByGroupID.reserveCapacity(manifest.routeGroups.count)
        for assignment in manifest.routeGroupAssignments {
            guard let groupID = assignment.groupID else { continue }
            memberSetsByGroupID[groupID, default: []].insert(assignment.workoutID)
        }
        var survivingGroups: [WorkoutRouteGroup] = []
        survivingGroups.reserveCapacity(manifest.routeGroups.count)
        for group in manifest.routeGroups {
            guard let members = memberSetsByGroupID[group.id], !members.isEmpty else { continue }
            var reconciled = group
            if let pinned = reconciled.pinnedRepresentativeWorkoutID,
               !members.contains(pinned) {
                reconciled.pinnedRepresentativeWorkoutID = nil
            }
            if let summary = reconciled.representativeSummary,
               !members.contains(summary.workoutID) {
                reconciled.representativeSummary = bestSummary(
                    manifest.workoutIDs.filter { members.contains($0) },
                    manifest
                )
            }
            survivingGroups.append(reconciled)
        }
        manifest.routeGroups = survivingGroups
        manifest.sortRouteGroupAssignmentsDeterministically()
    }
}
