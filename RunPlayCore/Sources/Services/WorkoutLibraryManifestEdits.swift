import Foundation

/// The validation and manifest edits behind `WorkoutLibraryStoreActor`'s
/// organization operations: tags, tag assignments, smart collections, and
/// manual route-group changes. Pure value work: the actor reads the
/// manifest, calls one edit, and writes the manifest when the edit reports a
/// change, in that order. An edit that throws leaves the manifest unsaved.
enum WorkoutLibraryManifestEdits {

    // MARK: - Tags

    static func createTag(
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy,
        in manifest: inout WorkoutLibraryManifest
    ) throws -> WorkoutTag {
        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: manifest.tags.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.tags)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        let tag = WorkoutTag(name: normalized.display, color: color)
        manifest.tags.append(tag)
        return tag
    }

    /// Returns the tag and whether it changed.
    static func updateTag(
        id: UUID,
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy,
        in manifest: inout WorkoutLibraryManifest
    ) throws -> (tag: WorkoutTag, changed: Bool) {
        guard let index = manifest.tags.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }

        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.tags, excludingID: id)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        var tag = manifest.tags[index]
        if tag.name == normalized.display, tag.color == color {
            return (tag, false)
        }
        tag.name = normalized.display
        tag.color = color
        manifest.tags[index] = tag
        return (tag, true)
    }

    static func deleteTag(id: UUID, in manifest: inout WorkoutLibraryManifest) throws {
        guard manifest.tags.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }
        manifest.deleteTag(id: id)
    }

    /// Returns whether the order changed.
    static func reorderTags(_ orderedIDs: [UUID], in manifest: inout WorkoutLibraryManifest) throws -> Bool {
        let currentIDs = manifest.tags.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Tag reorder list must include every tag exactly once."))
        }
        if orderedIDs == currentIDs {
            return false
        }
        let byID = Dictionary(uniqueKeysWithValues: manifest.tags.map { ($0.id, $0) })
        manifest.tags = orderedIDs.compactMap { byID[$0] }
        return true
    }

    // MARK: - Tag assignments

    /// Returns whether the workout's tag set changed.
    static func setTags(
        _ tagIDs: Set<UUID>,
        forWorkoutID workoutID: UUID,
        policy: WorkoutTagPolicy,
        in manifest: inout WorkoutLibraryManifest
    ) throws -> Bool {
        guard manifest.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        let validTagIDs = Set(manifest.tags.map(\.id))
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

        let current = manifest.tagIDs(forWorkoutID: workoutID)
        if current == tagIDs {
            return false
        }
        manifest.setTagIDs(tagIDs, forWorkoutID: workoutID)
        return true
    }

    /// Returns whether any workout's tag set changed.
    ///
    /// On a throw, `manifest` may be partly changed, and the caller must
    /// discard it.
    static func updateTags(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>,
        policy: WorkoutTagPolicy,
        in manifest: inout WorkoutLibraryManifest
    ) throws -> Bool {
        let libraryIDs = Set(manifest.workoutIDs)
        guard workoutIDs.isSubset(of: libraryIDs) else {
            if let missing = workoutIDs.first(where: { !libraryIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown workout in bulk tag update."))
        }

        let validTagIDs = Set(manifest.tags.map(\.id))
        let referenced = addTagIDs.union(removeTagIDs)
        guard referenced.isSubset(of: validTagIDs) else {
            if let missing = referenced.first(where: { !validTagIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.tagNotFound(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown tag in bulk update."))
        }

        var changed = false
        for workoutID in workoutIDs {
            var next = manifest.tagIDs(forWorkoutID: workoutID)
            let before = next
            next.formUnion(addTagIDs)
            next.subtract(removeTagIDs)
            do {
                try policy.validateAssignmentCount(next.count)
            } catch let error as WorkoutTagPolicy.ValidationError {
                throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
            }
            if next != before {
                manifest.setTagIDs(next, forWorkoutID: workoutID)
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
        in manifest: inout WorkoutLibraryManifest
    ) throws -> WorkoutSmartCollection {
        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: manifest.smartCollections.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.smartCollections)
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(manifest.tags.map(\.id))
        )

        let collection = WorkoutSmartCollection(name: normalized.display, query: sanitizedQuery)
        manifest.smartCollections.append(collection)
        return collection
    }

    /// Returns the collection and whether it changed.
    static func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy,
        in manifest: inout WorkoutLibraryManifest
    ) throws -> (collection: WorkoutSmartCollection, changed: Bool) {
        guard let index = manifest.smartCollections.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }

        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(
                normalized,
                existing: manifest.smartCollections,
                excludingID: id
            )
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(manifest.tags.map(\.id))
        )

        var collection = manifest.smartCollections[index]
        if collection.name == normalized.display, collection.query == sanitizedQuery {
            return (collection, false)
        }
        collection.name = normalized.display
        collection.query = sanitizedQuery
        manifest.smartCollections[index] = collection
        return (collection, true)
    }

    static func deleteSmartCollection(id: UUID, in manifest: inout WorkoutLibraryManifest) throws {
        guard manifest.smartCollections.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }
        manifest.smartCollections.removeAll { $0.id == id }
    }

    /// Returns whether the order changed.
    static func reorderSmartCollections(
        _ orderedIDs: [UUID],
        in manifest: inout WorkoutLibraryManifest
    ) throws -> Bool {
        let currentIDs = manifest.smartCollections.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidSmartCollection(
                coreLocalized("Smart collection reorder list must include every collection exactly once.")
            )
        }
        if orderedIDs == currentIDs {
            return false
        }
        let byID = Dictionary(uniqueKeysWithValues: manifest.smartCollections.map { ($0.id, $0) })
        manifest.smartCollections = orderedIDs.compactMap { byID[$0] }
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

    static func renameRouteGroup(id: UUID, name: String?, in manifest: inout WorkoutLibraryManifest) throws {
        guard let index = manifest.routeGroups.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(id)
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        manifest.routeGroups[index].name = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
    }

    static func mergeRouteGroups(
        sourceID: UUID,
        into targetID: UUID,
        in manifest: inout WorkoutLibraryManifest
    ) throws {
        guard sourceID != targetID else {
            throw WorkoutLibraryStoreError.invalidRouteGroup(coreLocalized("Cannot merge a route into itself."))
        }
        guard let sourceIndex = manifest.routeGroups.firstIndex(where: { $0.id == sourceID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(sourceID)
        }
        guard let targetIndex = manifest.routeGroups.firstIndex(where: { $0.id == targetID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(targetID)
        }

        for index in manifest.routeGroupAssignments.indices {
            if manifest.routeGroupAssignments[index].groupID == sourceID {
                manifest.routeGroupAssignments[index] = WorkoutRouteGroupAssignment(
                    workoutID: manifest.routeGroupAssignments[index].workoutID,
                    groupID: targetID,
                    algorithmVersion: manifest.routeGroupAssignments[index].algorithmVersion
                )
            }
        }
        // Saved collections on the merged-away group follow its members into
        // the surviving group instead of falling back to Any Route on open.
        for index in manifest.smartCollections.indices {
            if manifest.smartCollections[index].query.filter.route == .group(sourceID) {
                manifest.smartCollections[index].query.filter.route = .group(targetID)
            }
        }
        let sourceSummary = manifest.routeGroups[sourceIndex].representativeSummary
        if manifest.routeGroups[targetIndex].pinnedRepresentativeWorkoutID == nil,
           let sourceSummary,
           let targetSummary = manifest.routeGroups[targetIndex].representativeSummary,
           sourceSummary.ranksAbove(targetSummary) {
            manifest.routeGroups[targetIndex].representativeSummary = sourceSummary
        }
        manifest.routeGroups.remove(at: sourceIndex)
        manifest.sortRouteGroupAssignmentsDeterministically()
    }

    /// Removes one workout from its route group, keeping an evaluated-`nil`
    /// record. Returns whether anything changed: `false` when the workout is
    /// in no group. `bestSummary` loads the remaining members' snapshots when
    /// the group needs a new representative.
    static func removeWorkoutFromRouteGroup(
        workoutID: UUID,
        in manifest: inout WorkoutLibraryManifest,
        bestSummary: (_ workoutIDs: [UUID], _ manifest: WorkoutLibraryManifest) -> WorkoutRouteGroupSummary?
    ) -> Bool {
        guard let assignment = manifest.routeGroupAssignment(forWorkoutID: workoutID),
              let groupID = assignment.groupID,
              let groupIndex = manifest.routeGroups.firstIndex(where: { $0.id == groupID })
        else {
            return false
        }

        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workoutID,
            groupID: nil,
            algorithmVersion: RouteGroupingPolicy.default.algorithmVersion,
            removedByUser: true
        ))

        // Repair the group's cached representative when the removed workout
        // was it, by rescanning the remaining members' snapshots. Bounded by
        // one group's membership; a manual action can afford it.
        let remainingMemberIDs = manifest.routeGroupMemberIDs(groupID: groupID)
        if remainingMemberIDs.isEmpty {
            manifest.routeGroups.remove(at: groupIndex)
        } else {
            if manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == workoutID {
                manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
            }
            let needsNewRepresentative =
                manifest.routeGroups[groupIndex].representativeSummary?.workoutID == workoutID
                || manifest.routeGroups[groupIndex].representativeSummary == nil
            if needsNewRepresentative, let replacement = bestSummary(remainingMemberIDs, manifest) {
                manifest.routeGroups[groupIndex].representativeSummary = replacement
            }
        }
        return true
    }

    /// Drops a deleted workout's route-group record and repairs the group it
    /// left: representative pin and summary, and removal of an emptied
    /// group. `bestSummary` loads the remaining members' snapshots.
    static func removeDeletedWorkoutFromRouteGroup(
        id: UUID,
        in manifest: inout WorkoutLibraryManifest,
        bestSummary: (_ workoutIDs: [UUID], _ manifest: WorkoutLibraryManifest) -> WorkoutRouteGroupSummary?
    ) {
        guard let removedAssignment = manifest.routeGroupAssignment(forWorkoutID: id),
              let removedGroupID = removedAssignment.groupID,
              let groupIndex = manifest.routeGroups.firstIndex(where: { $0.id == removedGroupID })
        else {
            return
        }
        manifest.routeGroupAssignments.removeAll { $0.workoutID == id }
        let remainingMemberIDs = manifest.routeGroupMemberIDs(groupID: removedGroupID)
        if remainingMemberIDs.isEmpty {
            manifest.routeGroups.remove(at: groupIndex)
        } else {
            if manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == id {
                manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
            }
            if manifest.routeGroups[groupIndex].representativeSummary?.workoutID == id {
                manifest.routeGroups[groupIndex].representativeSummary = bestSummary(
                    remainingMemberIDs,
                    manifest
                )
            }
        }
        manifest.sortRouteGroupAssignmentsDeterministically()
    }
}
