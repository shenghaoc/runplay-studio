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
/// workout details (name and notes), and the errors of the tag and collection
/// editors.
@Observable
final class LibraryOrganizationModel {
    /// Local favourite markers for library workouts (not demos).
    var favoriteWorkoutIDs: Set<UUID> = []

    /// User-defined tags (library organisation; empty for demos).
    var tags: [WorkoutTag] = []

    /// Smart collections (saved dynamic All Runs queries).
    var smartCollections: [WorkoutSmartCollection] = []

    /// Transient tag/collection editor error (stays in the sheet).
    var organizationEditError: String?

    @ObservationIgnored
    weak var host: (any LibraryOrganizationHost)?
    /// Records the favourite, tag, name and notes edits for Undo, and runs
    /// them one after another. The steps it records return false when the
    /// library no longer holds what they would change back.
    @ObservationIgnored
    var undo = LibraryUndoModel()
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
    func setFavorite(_ isFavorite: Bool, workoutID: UUID) async -> Bool {
        await undo.inOrder { [self] in
            guard favoriteWorkoutIDs.contains(workoutID) != isFavorite else {
                return await saveFavorite(isFavorite, workoutID: workoutID)
            }
            guard await saveFavorite(isFavorite, workoutID: workoutID) else { return false }
            undo.record(
                isFavorite ? studioLocalized("Add to Favourites") : studioLocalized("Remove from Favourites"),
                undo: { [weak self] in
                    await self?.changeFavorite(from: isFavorite, to: !isFavorite, workoutID: workoutID) ?? false
                },
                redo: { [weak self] in
                    await self?.changeFavorite(from: !isFavorite, to: isFavorite, workoutID: workoutID) ?? false
                }
            )
            return true
        }
    }

    private func changeFavorite(from current: Bool, to isFavorite: Bool, workoutID: UUID) async -> Bool {
        guard favoriteWorkoutIDs.contains(workoutID) == current else { return false }
        return await saveFavorite(isFavorite, workoutID: workoutID)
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
        await undo.inOrder { [self] in await removeTag(id: id) }
    }

    private func removeTag(id: UUID) async -> Bool {
        organizationEditError = nil
        guard let store, host?.hasPersistedLibrary == true else {
            organizationEditError = studioLocalized("Tags require a saved local library.")
            return false
        }
        do {
            try await store.deleteTag(id: id)
            // The recorded edits can name this tag, and it does not come back.
            undo.forgetAll()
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
    func setTags(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID) async -> Bool {
        await undo.inOrder { [self] in
            let earlier = tagSets(of: [workoutID])
            guard await saveTags(tagIDs, forWorkoutID: workoutID) else { return false }
            recordTagEdit(from: earlier, to: [workoutID: tagIDs])
            return true
        }
    }

    private func tagSets(of workoutIDs: some Sequence<UUID>) -> [UUID: Set<UUID>] {
        var tagSets: [UUID: Set<UUID>] = [:]
        for id in workoutIDs {
            tagSets[id] = workoutLibrary.entry(for: id)?.tagIDs ?? []
        }
        return tagSets
    }

    private func recordTagEdit(from earlier: [UUID: Set<UUID>], to later: [UUID: Set<UUID>]) {
        guard earlier != later else { return }
        undo.record(
            studioLocalized("Edit Tags"),
            undo: { [weak self] in await self?.changeTags(from: later, to: earlier) ?? false },
            redo: { [weak self] in await self?.changeTags(from: earlier, to: later) ?? false }
        )
    }

    /// Gives each run its own tags, in one save.
    private func changeTags(from current: [UUID: Set<UUID>], to tagSets: [UUID: Set<UUID>]) async -> Bool {
        guard let store, self.tagSets(of: current.keys) == current else { return false }
        do {
            try await store.setTags(tagSets, policy: .default)
            workoutLibrary.applyBulkWorkoutTagChange(changes: tagSets)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            return false
        }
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
        removeTagIDs: Set<UUID>
    ) async -> Bool {
        await undo.inOrder { [self] in
            let edited = workoutIDs.intersection(host?.libraryWorkoutIDs ?? [])
            let earlier = tagSets(of: edited)
            guard await saveTagChanges(workoutIDs: workoutIDs, addTagIDs: addTagIDs, removeTagIDs: removeTagIDs) else {
                return false
            }
            recordTagEdit(from: earlier, to: tagSets(of: edited))
            return true
        }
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
    ///
    /// `edit` gets the run as it is when its turn comes, so a field that it
    /// leaves alone keeps what an earlier edit gave it.
    func updateWorkoutMetadata(workoutID: UUID, edit: @escaping (inout WorkoutMetadata) -> Void) async throws {
        let result: Result<Void, any Error> = await undo.inOrder { [self] in
            let earlier = host?.workout(id: workoutID)?.metadata
            var edited = earlier ?? WorkoutMetadata()
            edit(&edited)
            do {
                try await saveWorkoutMetadata(
                    workoutID: workoutID, name: edited.name, notes: edited.notes, policy: .default
                )
            } catch {
                return .failure(error)
            }
            if let earlier, let saved = host?.workout(id: workoutID)?.metadata {
                recordMetadataEdit(workoutID: workoutID, from: earlier, to: saved)
            }
            return .success(())
        }
        try result.get()
    }

    private func recordMetadataEdit(workoutID: UUID, from earlier: WorkoutMetadata, to saved: WorkoutMetadata) {
        guard earlier.name != saved.name || earlier.notes != saved.notes else { return }
        undo.record(
            earlier.notes == saved.notes ? studioLocalized("Rename Run") : studioLocalized("Edit Run Details"),
            undo: { [weak self] in
                await self?.changeWorkoutMetadata(workoutID: workoutID, from: saved, to: earlier) ?? false
            },
            redo: { [weak self] in
                await self?.changeWorkoutMetadata(workoutID: workoutID, from: earlier, to: saved) ?? false
            }
        )
    }

    /// Gives the run a name and notes that it had. They go back as they were:
    /// an imported name can be longer than the limit for a typed one.
    private func changeWorkoutMetadata(
        workoutID: UUID,
        from current: WorkoutMetadata,
        to metadata: WorkoutMetadata
    ) async -> Bool {
        guard let held = host?.workout(id: workoutID)?.metadata,
              held.name == current.name, held.notes == current.notes else { return false }
        do {
            try await saveWorkoutMetadata(
                workoutID: workoutID, name: metadata.name, notes: metadata.notes, policy: nil
            )
            return true
        } catch {
            return false
        }
    }

    private func saveWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?,
        policy: WorkoutMetadataEditingPolicy?
    ) async throws {
        guard let store, let host, host.hasPersistedLibrary, host.libraryWorkoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.invalidMetadata(
                studioLocalized("Details can only be edited for imported library workouts.")
            )
        }
        guard host.workout(id: workoutID) != nil else {
            throw WorkoutLibraryStoreError.invalidMetadata(studioLocalized("Workout is not in the library."))
        }
        let updated = try await store.updateWorkoutMetadata(
            workoutID: workoutID,
            name: name,
            notes: notes,
            policy: policy
        )
        host.applyEditedWorkout(updated)
        workoutLibrary.applyWorkoutUpdate(WorkoutSummary(updated))
    }

}
