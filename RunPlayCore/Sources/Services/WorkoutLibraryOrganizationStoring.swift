import Foundation

/// Favourites, workout details, tags and smart collections of the workout
/// library.
///
/// The organization model depends on this role instead of the whole store
/// actor. Callers pass every policy explicitly.
public protocol WorkoutLibraryOrganizationStoring: Sendable {
    func setFavorite(_ isFavorite: Bool, workoutID: UUID) async throws
    /// Without a policy the text is saved as it is; that is for text the
    /// library held before.
    func updateWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?,
        policy: WorkoutMetadataEditingPolicy?
    ) async throws -> RunWorkout
    func createTag(name: String, color: WorkoutTagColor, policy: WorkoutTagPolicy) async throws -> WorkoutTag
    func updateTag(
        id: UUID,
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy
    ) async throws -> WorkoutTag
    func deleteTag(id: UUID) async throws
    func reorderTags(_ orderedIDs: [UUID]) async throws
    func setTags(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID, policy: WorkoutTagPolicy) async throws
    /// Gives every run its own tag set in one save: all of them or none.
    func setTags(_ tagIDsByWorkoutID: [UUID: Set<UUID>], policy: WorkoutTagPolicy) async throws
    func updateTags(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>,
        policy: WorkoutTagPolicy
    ) async throws
    func createSmartCollection(
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy
    ) async throws -> WorkoutSmartCollection
    func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy
    ) async throws -> WorkoutSmartCollection
    func renameSmartCollection(
        id: UUID,
        name: String,
        policy: WorkoutSmartCollectionPolicy
    ) async throws -> WorkoutSmartCollection
    func deleteSmartCollection(id: UUID) async throws
    func reorderSmartCollections(_ orderedIDs: [UUID]) async throws
}

extension WorkoutLibraryStoreActor: WorkoutLibraryOrganizationStoring {}
