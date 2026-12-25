import Foundation
import Observation
import RunPlayCore

/// What the library-organization model needs from the application state.
protocol LibraryOrganizationHost: AnyObject {
    var hasPersistedLibrary: Bool { get }
    var libraryWorkoutIDs: Set<UUID> { get }
    func workout(id: UUID) -> WorkoutSummary?
    /// Put an edited workout everywhere the application holds a copy.
    func applyEditedWorkout(_ workout: RunWorkout)
    func presentError(_ message: String)
}

/// Owns the library organization: favourites, tags, smart collections and
/// workout details (name and notes), and their editor errors.
@Observable
final class LibraryOrganizationModel {
    /// Local favourite markers for library workouts (not demos).
    var favoriteWorkoutIDs: Set<UUID> = []

    /// User-defined tags (library organisation; empty for demos).
    var tags: [WorkoutTag] = []

    /// Smart collections (saved dynamic All Runs queries).
    var smartCollections: [WorkoutSmartCollection] = []

    /// Transient metadata editor error (stays in the sheet; not a workspace overlay).
    var metadataEditError: String?

    /// Transient tag/collection editor error (stays in the sheet).
    var organizationEditError: String?

    @ObservationIgnored
    weak var host: (any LibraryOrganizationHost)?
    /// Records the favourite, tag, name and notes edits for Undo.
    @ObservationIgnored
    var undo: LibraryUndoModel?
    private let store: (any WorkoutLibraryOrganizationStoring)?
    private let workoutLibrary: WorkoutLibraryViewModel
    private let announcementPolicy: AccessibilityAnnouncementPolicy

    init(
        store: (any WorkoutLibraryOrganizationStoring)?,
        workoutLibrary: WorkoutLibraryViewModel,
        announcementPolicy: AccessibilityAnnouncementPolicy
    ) {
        self.store = store
        self.workoutLibrary = workoutLibrary
        self.announcementPolicy = announcementPolicy
    }

    /// Whether favourite actions apply (imported library workouts only).
    func canFavorite(_ workout: some Identifiable<UUID>) -> Bool {
        canEditLibraryMetadata(workout)
    }

    /// Whether name/notes editing applies (persisted library IDs only, never demos).
    func canEditLibraryMetadata(_ workout: some Identifiable<UUID>) -> Bool {
        guard let host else { return false }
        return store != nil
            && host.hasPersistedLibrary
            && host.libraryWorkoutIDs.contains(workout.id)
    }

    /// Set or clear the favourite mark of a library workout. Reports an error for
    /// demos.
    @discardableResult
    func setFavorite(_ isFavorite: Bool, workoutID: UUID, recordsUndo: Bool = true) async -> Bool {
        let wasFavorite = favoriteWorkoutIDs.contains(workoutID)
        guard await saveFavorite(isFavorite, workoutID: workoutID) else { return false }
        if recordsUndo, wasFavorite != isFavorite {
            undo?.record(
                isFavorite ? studioLocalized("Add to Favourites") : studioLocalized("Remove from Favourites"),
                undo: { [weak self] in
                    await self?.setFavorite(wasFavorite, workoutID: workoutID, recordsUndo: false) ?? false
                },
                redo: { [weak self] in
                    await self?.setFavorite(isFavorite, workoutID: workoutID, recordsUndo: false) ?? false
                }
            )
        }
        return true
    }

    private func saveFavorite(_ isFavorite: Bool, workoutID: UUID) async -> Bool {
        guard let store, let host, host.hasPersistedLibrary, host.libraryWorkoutIDs.contains(workoutID) else {
            self.host?.presentError(studioLocalized("Favourites apply to imported library workouts, not bundled demos."))
            return false
        }
        guard let workout = host.workout(id: workoutID) else {
            return false
        }
        guard canFavorite(workout) else {
            host.presentError(studioLocalized("Favourites apply to imported library workouts, not bundled demos."))
            return false
        }
        do {
            try await store.setFavorite(isFavorite, workoutID: workoutID)
            if isFavorite {
                favoriteWorkoutIDs.insert(workoutID)
            } else {
                favoriteWorkoutIDs.remove(workoutID)
            }
            workoutLibrary.applyFavoriteChange(workoutID: workoutID, isFavorite: isFavorite)
            return true
        } catch {
            host.presentError(studioLocalized("Could not update favourite: \(error.localizedDescription)"))
            return false
        }
    }

    /// Whether tags can be assigned (persisted library workouts only, never demos).
    func canTag(_ workout: some Identifiable<UUID>) -> Bool {
        canEditLibraryMetadata(workout)
    }

    /// Whether organisation management (tags/collections) is available.
    var canManageOrganization: Bool {
        store != nil && host?.hasPersistedLibrary == true
    }

    // MARK: - Tags & smart collections

    @discardableResult
    func createTag(name: String, color: WorkoutTagColor) async -> WorkoutTag? {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Tags require a saved local library.")
            return nil
        }
        do {
            let tag = try await store.createTag(name: name, color: color, policy: .default)
            tags.append(tag)
            workoutLibrary.applyTagDefinitions(tags)
            announcementPolicy.handle(.tagUpdateCompleted)
            return tag
        } catch {
            organizationEditError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func updateTag(id: UUID, name: String, color: WorkoutTagColor) async -> WorkoutTag? {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Tags require a saved local library.")
            return nil
        }
        do {
            let tag = try await store.updateTag(id: id, name: name, color: color, policy: .default)
            if let index = tags.firstIndex(where: { $0.id == id }) {
                tags[index] = tag
            }
            workoutLibrary.applyTagDefinitions(tags)
            announcementPolicy.handle(.tagUpdateCompleted)
            return tag
        } catch {
            organizationEditError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func deleteTag(id: UUID) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Tags require a saved local library.")
            return false
        }
        do {
            try await store.deleteTag(id: id)
            // The recorded edits can name this tag, and it does not come back.
            undo?.forgetAll()
            tags.removeAll { $0.id == id }
            var assignmentChanges: [UUID: Set<UUID>] = [:]
            for entry in workoutLibrary.entries where entry.tagIDs.contains(id) {
                var next = entry.tagIDs
                next.remove(id)
                assignmentChanges[entry.id] = next
            }
            if !assignmentChanges.isEmpty {
                workoutLibrary.applyBulkWorkoutTagChange(changes: assignmentChanges)
            }
            workoutLibrary.applyTagDefinitions(tags)
            for index in smartCollections.indices {
                smartCollections[index].query.filter.tags = stripTag(
                    id,
                    from: smartCollections[index].query.filter.tags
                )
            }
            workoutLibrary.applySmartCollectionChange(smartCollections)
            let repairedActiveFilter = stripTag(id, from: workoutLibrary.tagFilter)
            if repairedActiveFilter != workoutLibrary.tagFilter {
                workoutLibrary.tagFilter = repairedActiveFilter
            }
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func reorderTags(_ orderedIDs: [UUID]) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else { return false }
        do {
            try await store.reorderTags(orderedIDs)
            let byID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
            tags = orderedIDs.compactMap { byID[$0] }
            workoutLibrary.applyTagDefinitions(tags)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setTags(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID, recordsUndo: Bool = true) async -> Bool {
        let earlier = workoutLibrary.entry(for: workoutID)?.tagIDs ?? []
        guard await saveTags(tagIDs, forWorkoutID: workoutID) else { return false }
        if recordsUndo, earlier != tagIDs {
            undo?.record(
                studioLocalized("Edit Tags"),
                undo: { [weak self] in
                    await self?.setTags(earlier, forWorkoutID: workoutID, recordsUndo: false) ?? false
                },
                redo: { [weak self] in
                    await self?.setTags(tagIDs, forWorkoutID: workoutID, recordsUndo: false) ?? false
                }
            )
        }
        return true
    }

    private func saveTags(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID) async -> Bool {
        organizationEditError = nil
        guard let store, let host, host.hasPersistedLibrary, host.libraryWorkoutIDs.contains(workoutID) else {
            organizationEditError = studioLocalized("Tags apply to imported library workouts, not bundled demos.")
            return false
        }
        do {
            try await store.setTags(tagIDs, forWorkoutID: workoutID, policy: .default)
            workoutLibrary.applyWorkoutTagChange(workoutID: workoutID, tagIDs: tagIDs)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    /// One edit of several runs is one step for Undo: it gives every run
    /// the tags it had before.
    @discardableResult
    func updateTags(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>,
        recordsUndo: Bool = true
    ) async -> Bool {
        var earlier: [UUID: Set<UUID>] = [:]
        for id in workoutIDs.intersection(host?.libraryWorkoutIDs ?? []) {
            earlier[id] = workoutLibrary.entry(for: id)?.tagIDs ?? []
        }
        guard await saveTagChanges(workoutIDs: workoutIDs, addTagIDs: addTagIDs, removeTagIDs: removeTagIDs) else {
            return false
        }
        if recordsUndo {
            undo?.record(
                studioLocalized("Edit Tags"),
                undo: { [weak self] in
                    await self?.restoreTags(earlier) ?? false
                },
                redo: { [weak self] in
                    await self?.updateTags(
                        workoutIDs: workoutIDs,
                        addTagIDs: addTagIDs,
                        removeTagIDs: removeTagIDs,
                        recordsUndo: false
                    ) ?? false
                }
            )
        }
        return true
    }

    /// Gives each run the tags it had. It stops at the first run that fails.
    private func restoreTags(_ earlier: [UUID: Set<UUID>]) async -> Bool {
        for (workoutID, tagIDs) in earlier {
            guard await setTags(tagIDs, forWorkoutID: workoutID, recordsUndo: false) else { return false }
        }
        return true
    }

    private func saveTagChanges(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>
    ) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Tags require a saved local library.")
            return false
        }
        let valid = workoutIDs.intersection(host?.libraryWorkoutIDs ?? [])
        guard !valid.isEmpty else {
            organizationEditError = studioLocalized("Select imported library workouts to edit tags.")
            return false
        }
        do {
            try await store.updateTags(
                workoutIDs: valid,
                addTagIDs: addTagIDs,
                removeTagIDs: removeTagIDs,
                policy: .default
            )
            var changes: [UUID: Set<UUID>] = [:]
            for id in valid {
                var next = workoutLibrary.entry(for: id)?.tagIDs ?? []
                next.formUnion(addTagIDs)
                next.subtract(removeTagIDs)
                changes[id] = next
            }
            workoutLibrary.applyBulkWorkoutTagChange(changes: changes)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func createSmartCollection(name: String, query: WorkoutLibrarySavedQuery) async -> WorkoutSmartCollection? {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Smart collections require a saved local library.")
            return nil
        }
        do {
            let collection = try await store.createSmartCollection(name: name, query: query, policy: .default)
            smartCollections.append(collection)
            workoutLibrary.didCreateSmartCollection(collection)
            announcementPolicy.handle(.smartCollectionUpdated)
            return collection
        } catch {
            organizationEditError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery
    ) async -> WorkoutSmartCollection? {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Smart collections require a saved local library.")
            return nil
        }
        do {
            let collection: WorkoutSmartCollection
            if let existing = smartCollections.first(where: { $0.id == id }), existing.name != name {
                // A rename must not write back the cached query: route-group
                // merges rewrite the stored query before this cache adopts it.
                collection = try await store.renameSmartCollection(
                    id: id,
                    name: name,
                    policy: .default
                )
            } else {
                collection = try await store.updateSmartCollection(
                    id: id,
                    name: name,
                    query: query,
                    policy: .default
                )
            }
            if let index = smartCollections.firstIndex(where: { $0.id == id }) {
                smartCollections[index] = collection
            }
            // Update definitions only. Do not clear Modified — rename/external
            // query saves must not discard an unsaved working All Runs query.
            // Explicit Update Collection uses markActiveCollectionUpdated after success.
            workoutLibrary.applySmartCollectionChange(smartCollections)
            announcementPolicy.handle(.smartCollectionUpdated)
            return collection
        } catch {
            organizationEditError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func deleteSmartCollection(id: UUID) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Smart collections require a saved local library.")
            return false
        }
        do {
            try await store.deleteSmartCollection(id: id)
            smartCollections.removeAll { $0.id == id }
            workoutLibrary.didDeleteSmartCollection(id: id)
            announcementPolicy.handle(.smartCollectionUpdated)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func reorderSmartCollections(_ orderedIDs: [UUID]) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else { return false }
        do {
            try await store.reorderSmartCollections(orderedIDs)
            let byID = Dictionary(uniqueKeysWithValues: smartCollections.map { ($0.id, $0) })
            smartCollections = orderedIDs.compactMap { byID[$0] }
            workoutLibrary.applySmartCollectionChange(smartCollections)
            announcementPolicy.handle(.smartCollectionUpdated)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    /// Persist the active modified collection query.
    @discardableResult
    func updateActiveSmartCollectionFromCurrentQuery() async -> Bool {
        guard case .smartCollection(let id, true) = workoutLibrary.queryContext,
              let existing = smartCollections.first(where: { $0.id == id }) else {
            return false
        }
        let updated = await updateSmartCollection(
            id: id,
            name: existing.name,
            query: workoutLibrary.currentSavedQuery()
        )
        guard let updated else { return false }
        workoutLibrary.markActiveCollectionUpdated(updated)
        return true
    }

    private func stripTag(_ id: UUID, from filter: WorkoutLibraryTagFilter) -> WorkoutLibraryTagFilter {
        switch filter {
        case .anyTags, .untaggedOnly:
            return filter
        case .selected(let tagIDs, let match):
            var remaining = tagIDs
            remaining.remove(id)
            if remaining.isEmpty { return .anyTags }
            return .selected(tagIDs: remaining, match: match)
        }
    }

    /// Persist name/notes for a library workout. UI updates only after success.
    @discardableResult
    func updateWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?,
        recordsUndo: Bool = true
    ) async -> Bool {
        let earlier = host?.workout(id: workoutID)?.metadata
        guard await saveWorkoutMetadata(workoutID: workoutID, name: name, notes: notes) else { return false }
        let saved = host?.workout(id: workoutID)?.metadata
        if recordsUndo, let earlier, let saved, earlier.name != saved.name || earlier.notes != saved.notes {
            undo?.record(
                earlier.notes == saved.notes ? studioLocalized("Rename Run") : studioLocalized("Edit Run Details"),
                undo: { [weak self] in
                    await self?.updateWorkoutMetadata(
                        workoutID: workoutID, name: earlier.name, notes: earlier.notes, recordsUndo: false
                    ) ?? false
                },
                redo: { [weak self] in
                    await self?.updateWorkoutMetadata(
                        workoutID: workoutID, name: saved.name, notes: saved.notes, recordsUndo: false
                    ) ?? false
                }
            )
        }
        return true
    }

    private func saveWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?
    ) async -> Bool {
        metadataEditError = nil
        guard let store, let host, host.hasPersistedLibrary, host.libraryWorkoutIDs.contains(workoutID) else {
            metadataEditError = studioLocalized("Details can only be edited for imported library workouts.")
            return false
        }
        guard host.workout(id: workoutID) != nil else {
            metadataEditError = studioLocalized("Workout is not in the library.")
            return false
        }
        do {
            let updated = try await store.updateWorkoutMetadata(
                workoutID: workoutID,
                name: name,
                notes: notes,
                policy: .default
            )
            host.applyEditedWorkout(updated)
            workoutLibrary.applyWorkoutUpdate(WorkoutSummary(updated))
            return true
        } catch {
            metadataEditError = error.localizedDescription
            return false
        }
    }

}
