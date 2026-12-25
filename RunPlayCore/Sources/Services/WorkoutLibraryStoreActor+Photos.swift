import Foundation

/// The photos of the library's runs. See `SwiftDataWorkoutLibraryStore`'s
/// photo operations.
extension WorkoutLibraryStoreActor {
    /// The photos of a run in the order they were added.
    public func photos(workoutID: UUID) throws -> [RunPhoto] {
        try store.photos(workoutID: workoutID)
    }

    /// The library's copy of a photo's image, or nil when the photo is gone.
    public func photoImageData(id: UUID) throws -> Data? {
        try store.photoImageData(id: id)
    }

    /// Add photos to runs of the library.
    public func addPhotos(_ photos: [SwiftDataWorkoutLibraryStore.StoredPhoto]) throws {
        try store.addPhotos(photos)
    }

    /// Delete one photo and the library's copy of its image.
    public func deletePhoto(id: UUID) throws {
        try store.deletePhoto(id: id)
    }
}
