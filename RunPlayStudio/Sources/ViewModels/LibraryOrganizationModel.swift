import Foundation
import RunPlayCore

/// What the library-organization model needs from the application state.
@MainActor
protocol LibraryOrganizationHost: AnyObject {
    var hasPersistedLibrary: Bool { get }
    var libraryWorkoutIDs: Set<UUID> { get }
    func workout(id: UUID) -> WorkoutSummary?
    /// Put an edited workout everywhere the application holds a copy.
    func applyEditedWorkout(_ workout: RunWorkout)
    func requestSessionSave(replay: Bool)
    func presentError(_ message: String)
}

/// Owns the library organization: favourites, tags, smart collections and
/// workout details (name and notes), and their editor errors.
@MainActor
final class LibraryOrganizationModel: ObservableObject {
    /// Local favourite markers for library workouts (not demos).
    @Published var favoriteWorkoutIDs: Set<UUID> = []

    /// User-defined tags (library organisation; empty for demos).
    @Published var tags: [WorkoutTag] = []

    /// Smart collections (saved dynamic All Runs queries).
    @Published var smartCollections: [WorkoutSmartCollection] = []

    /// Transient metadata editor error (stays in the sheet; not a workspace overlay).
    @Published var metadataEditError: String?

    /// Transient tag/collection editor error (stays in the sheet).
    @Published var organizationEditError: String?

    weak var host: (any LibraryOrganizationHost)?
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

    /// Toggle favourite for a library workout. No-op / error for demos.
    @discardableResult
    func setFavorite(_ isFavorite: Bool, workoutID: UUID) async -> Bool {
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
            host.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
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
            tags.removeAll { $0.id == id }
            // Strip from local entry assignments and collection filters.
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
            // Repair in-memory collection filters.
            for index in smartCollections.indices {
                smartCollections[index].query.filter.tags = stripTag(
                    id,
                    from: smartCollections[index].query.filter.tags
                )
            }
            workoutLibrary.applySmartCollectionChange(smartCollections)
            // Repair active tag filter.
            let repairedActiveFilter = stripTag(id, from: workoutLibrary.tagFilter)
            if repairedActiveFilter != workoutLibrary.tagFilter {
                workoutLibrary.tagFilter = repairedActiveFilter
            }
            host?.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setTags(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID) async -> Bool {
        organizationEditError = nil
        guard let store, let host, host.hasPersistedLibrary, host.libraryWorkoutIDs.contains(workoutID) else {
            organizationEditError = studioLocalized("Tags apply to imported library workouts, not bundled demos.")
            return false
        }
        do {
            try await store.setTags(tagIDs, forWorkoutID: workoutID, policy: .default)
            workoutLibrary.applyWorkoutTagChange(workoutID: workoutID, tagIDs: tagIDs)
            host.requestSessionSave(replay: false)
            announcementPolicy.handle(.tagUpdateCompleted)
            return true
        } catch {
            organizationEditError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func updateTags(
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
            host?.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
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
                // merges can rewrite the stored query without this cache.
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
            host?.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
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
            host?.requestSessionSave(replay: false)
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
        // Only explicit Update Collection clears Modified after a successful save.
        workoutLibrary.markActiveCollectionUpdated(updated)
        host?.requestSessionSave(replay: false)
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
            host.requestSessionSave(replay: false)
            return true
        } catch {
            metadataEditError = error.localizedDescription
            return false
        }
    }

    /// Apply (creating once) a watch folder's default tag to a fresh import.
    /// A tag failure never fails the import itself; the workout is already
    /// durable.
    func applyWatchFolderTag(name: String, workoutID: UUID) async {
        guard let store, host?.hasPersistedLibrary == true else { return }
        do {
            let tag: WorkoutTag
            if let existing = tags.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                tag = existing
            } else {
                tag = try await store.createTag(name: name, color: .default, policy: .default)
                tags.append(tag)
            }
            try await store.setTags(
                Set([tag.id]),
                forWorkoutID: workoutID,
                policy: .default
            )
            workoutLibrary.applyWorkoutTagChange(
                workoutID: workoutID,
                tagIDs: Set([tag.id])
            )
            host?.requestSessionSave(replay: false)
        } catch {
            // Tag failure never fails the import itself; the workout is
            // already durable. The panel row stays "imported".
        }
    }
}
