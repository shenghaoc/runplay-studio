import Foundation

/// The validation and state edits behind `WorkoutLibraryStoreActor`'s
/// organization operations: tags, tag assignments, smart collections, and
/// manual route-group changes. Pure value work: the actor reads the
/// state, calls one edit, and writes the state when the edit reports a
/// change, in that order. An edit that throws leaves the state unsaved.
enum WorkoutLibraryStateEdits {

    // MARK: - Tags

    static func createTag(
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> WorkoutTag {
        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: state.tags.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: state.tags)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        let tag = WorkoutTag(name: normalized.display, color: color)
        state.tags.append(tag)
        return tag
    }

    /// Returns the tag and whether it changed.
    static func updateTag(
        id: UUID,
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> (tag: WorkoutTag, changed: Bool) {
        guard let index = state.tags.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }

        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: state.tags, excludingID: id)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        var tag = state.tags[index]
        if tag.name == normalized.display, tag.color == color {
            return (tag, false)
        }
        tag.name = normalized.display
        tag.color = color
        state.tags[index] = tag
        return (tag, true)
    }

    static func deleteTag(id: UUID, in state: inout WorkoutLibraryState) throws {
        guard state.tags.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }
        state.deleteTag(id: id)
    }

    /// Returns whether the order changed.
    static func reorderTags(_ orderedIDs: [UUID], in state: inout WorkoutLibraryState) throws -> Bool {
        let currentIDs = state.tags.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Tag reorder list must include every tag exactly once."))
        }
        if orderedIDs == currentIDs {
            return false
        }
        let byID = Dictionary(uniqueKeysWithValues: state.tags.map { ($0.id, $0) })
        state.tags = orderedIDs.compactMap { byID[$0] }
        return true
    }

    // MARK: - Tag assignments

    /// Returns whether the workout's tag set changed.
    static func setTags(
        _ tagIDs: Set<UUID>,
        forWorkoutID workoutID: UUID,
        policy: WorkoutTagPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> Bool {
        guard state.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        let validTagIDs = Set(state.tags.map(\.id))
        guard tagIDs.isSubset(of: validTagIDs) else {
            if let missing = tagIDs.first(where: { !validTagIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.tagNotFound(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown tag in assignment."))
        }
        do {
            try policy.validateAssignmentCount(tagIDs.count)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        let current = state.tagIDs(forWorkoutID: workoutID)
        if current == tagIDs {
            return false
        }
        state.setTagIDs(tagIDs, forWorkoutID: workoutID)
        return true
    }

    /// Returns whether any workout's tag set changed.
    ///
    /// On a throw, `state` may be partly changed, and the caller must
    /// discard it.
    static func updateTags(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>,
        policy: WorkoutTagPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> Bool {
        let libraryIDs = Set(state.workoutIDs)
        guard workoutIDs.isSubset(of: libraryIDs) else {
            if let missing = workoutIDs.first(where: { !libraryIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown workout in bulk tag update."))
        }

        let validTagIDs = Set(state.tags.map(\.id))
        let referenced = addTagIDs.union(removeTagIDs)
        guard referenced.isSubset(of: validTagIDs) else {
            if let missing = referenced.first(where: { !validTagIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.tagNotFound(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown tag in bulk update."))
        }

        var changed = false
        for workoutID in workoutIDs {
            var next = state.tagIDs(forWorkoutID: workoutID)
            let before = next
            next.formUnion(addTagIDs)
            next.subtract(removeTagIDs)
            do {
                try policy.validateAssignmentCount(next.count)
            } catch let error as WorkoutTagPolicy.ValidationError {
                throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
            }
            if next != before {
                state.setTagIDs(next, forWorkoutID: workoutID)
                changed = true
            }
        }
        return changed
    }

    // MARK: - Smart collections

    static func createSmartCollection(
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> WorkoutSmartCollection {
        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: state.smartCollections.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: state.smartCollections)
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(state.tags.map(\.id))
        )

        let collection = WorkoutSmartCollection(name: normalized.display, query: sanitizedQuery)
        state.smartCollections.append(collection)
        return collection
    }

    /// Returns the collection and whether it changed.
    static func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy,
        in state: inout WorkoutLibraryState
    ) throws -> (collection: WorkoutSmartCollection, changed: Bool) {
        guard let index = state.smartCollections.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }

        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(
                normalized,
                existing: state.smartCollections,
                excludingID: id
            )
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(state.tags.map(\.id))
        )

        var collection = state.smartCollections[index]
        if collection.name == normalized.display, collection.query == sanitizedQuery {
            return (collection, false)
        }
        collection.name = normalized.display
        collection.query = sanitizedQuery
        state.smartCollections[index] = collection
        return (collection, true)
    }

    static func deleteSmartCollection(id: UUID, in state: inout WorkoutLibraryState) throws {
        guard state.smartCollections.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }
        state.smartCollections.removeAll { $0.id == id }
    }

    /// Returns whether the order changed.
    static func reorderSmartCollections(
        _ orderedIDs: [UUID],
        in state: inout WorkoutLibraryState
    ) throws -> Bool {
        let currentIDs = state.smartCollections.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidSmartCollection(
                coreLocalized("Smart collection reorder list must include every collection exactly once.")
            )
        }
        if orderedIDs == currentIDs {
            return false
        }
        let byID = Dictionary(uniqueKeysWithValues: state.smartCollections.map { ($0.id, $0) })
        state.smartCollections = orderedIDs.compactMap { byID[$0] }
        return true
    }

    private static func sanitizeTagFilter(
        _ filter: WorkoutLibraryTagFilter,
        validTagIDs: Set<UUID>
    ) -> WorkoutLibraryTagFilter {
        switch filter {
        case .anyTags, .untaggedOnly:
            return filter
        case .selected(let tagIDs, let match):
            let kept = tagIDs.intersection(validTagIDs)
            if kept.isEmpty {
                return .anyTags
            }
            return .selected(tagIDs: kept, match: match)
        }
    }

    // MARK: - Route groups

    static func renameRouteGroup(id: UUID, name: String?, in state: inout WorkoutLibraryState) throws {
        guard let index = state.routeGroups.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(id)
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        state.routeGroups[index].name = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
    }

    static func mergeRouteGroups(
        sourceID: UUID,
        into targetID: UUID,
        in state: inout WorkoutLibraryState
    ) throws {
        guard sourceID != targetID else {
            throw WorkoutLibraryStoreError.invalidRouteGroup(coreLocalized("Cannot merge a route into itself."))
        }
        guard let sourceIndex = state.routeGroups.firstIndex(where: { $0.id == sourceID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(sourceID)
        }
        guard let targetIndex = state.routeGroups.firstIndex(where: { $0.id == targetID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(targetID)
        }

        for index in state.routeGroupAssignments.indices {
            if state.routeGroupAssignments[index].groupID == sourceID {
                state.routeGroupAssignments[index] = WorkoutRouteGroupAssignment(
                    workoutID: state.routeGroupAssignments[index].workoutID,
                    groupID: targetID,
                    removedByUser: state.routeGroupAssignments[index].removedByUser
                )
            }
        }
        // Saved collections on the merged-away group follow its members into
        // the surviving group instead of falling back to Any Route on open.
        for index in state.smartCollections.indices {
            if state.smartCollections[index].query.filter.route == .group(sourceID) {
                state.smartCollections[index].query.filter.route = .group(targetID)
            }
        }
        let sourceSummary = state.routeGroups[sourceIndex].representativeSummary
        if state.routeGroups[targetIndex].pinnedRepresentativeWorkoutID == nil,
           let sourceSummary,
           let targetSummary = state.routeGroups[targetIndex].representativeSummary,
           sourceSummary.ranksAbove(targetSummary) {
            state.routeGroups[targetIndex].representativeSummary = sourceSummary
        }
        state.routeGroups.remove(at: sourceIndex)
        state.sortRouteGroupAssignmentsDeterministically()
    }

    /// Removes one workout from its route group, keeping an evaluated-`nil`
    /// record. Returns whether anything changed: `false` when the workout is
    /// in no group. `bestSummary` loads the remaining members' snapshots when
    /// the group needs a new representative.
    static func removeWorkoutFromRouteGroup(
        workoutID: UUID,
        in state: inout WorkoutLibraryState,
        bestSummary: (_ workoutIDs: [UUID], _ state: WorkoutLibraryState) -> WorkoutRouteGroupSummary?
    ) -> Bool {
        guard let assignment = state.routeGroupAssignment(forWorkoutID: workoutID),
              let groupID = assignment.groupID,
              let groupIndex = state.routeGroups.firstIndex(where: { $0.id == groupID })
        else {
            return false
        }

        state.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workoutID,
            groupID: nil,
            removedByUser: true
        ))

        // Repair the group's cached representative when the removed workout
        // was it, by rescanning the remaining members' snapshots. Bounded by
        // one group's membership; a manual action can afford it.
        let remainingMemberIDs = state.routeGroupMemberIDs(groupID: groupID)
        if remainingMemberIDs.isEmpty {
            state.routeGroups.remove(at: groupIndex)
        } else {
            if state.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == workoutID {
                state.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
            }
            let needsNewRepresentative =
                state.routeGroups[groupIndex].representativeSummary?.workoutID == workoutID
                || state.routeGroups[groupIndex].representativeSummary == nil
            if needsNewRepresentative {
                // Without a readable member there is no representative, so the
                // group does not keep facts of a run that left it.
                state.routeGroups[groupIndex].representativeSummary = bestSummary(remainingMemberIDs, state)
            }
        }
        return true
    }

    /// Drops a deleted workout's route-group record and repairs the group it
    /// left: representative pin and summary, and removal of an emptied
    /// group. `bestSummary` loads the remaining members' snapshots.
    static func removeDeletedWorkoutFromRouteGroup(
        id: UUID,
        in state: inout WorkoutLibraryState,
        bestSummary: (_ workoutIDs: [UUID], _ state: WorkoutLibraryState) -> WorkoutRouteGroupSummary?
    ) {
        let removedAssignment = state.routeGroupAssignment(forWorkoutID: id)
        // The record goes with the run, whether or not it names a group.
        state.routeGroupAssignments.removeAll { $0.workoutID == id }
        guard let removedGroupID = removedAssignment?.groupID,
              let groupIndex = state.routeGroups.firstIndex(where: { $0.id == removedGroupID })
        else {
            return
        }
        let remainingMemberIDs = state.routeGroupMemberIDs(groupID: removedGroupID)
        if remainingMemberIDs.isEmpty {
            state.routeGroups.remove(at: groupIndex)
        } else {
            if state.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == id {
                state.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
            }
            if state.routeGroups[groupIndex].representativeSummary?.workoutID == id {
                state.routeGroups[groupIndex].representativeSummary = bestSummary(
                    remainingMemberIDs,
                    state
                )
            }
        }
        state.sortRouteGroupAssignmentsDeterministically()
    }
}
