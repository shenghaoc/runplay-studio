import Foundation
import SwiftData

/// The photos of the library's runs.
///
/// A photo belongs to one listed run. It is deleted in the save that deletes
/// its run (`deletePhotos(ofWorkoutIDs:in:)`).
extension SwiftDataWorkoutLibraryStore {

    /// A photo and the library's copy of its image, ready to be written.
    public struct StoredPhoto: Sendable {
        public let photo: RunPhoto
        public let imageData: Data

        public init(photo: RunPhoto, imageData: Data) {
            self.photo = photo
            self.imageData = imageData
        }
    }

    /// The photos of a run in the order they were added. Reads no image.
    func photos(workoutID: UUID) throws -> [RunPhoto] {
        try read { context in
            try Self.photoRows(workoutID: workoutID, in: context).map(\.value)
        }
    }

    /// The library's copy of a photo's image, or nil when the photo is gone.
    func photoImageData(id: UUID) throws -> Data? {
        try read { context in
            var descriptor = FetchDescriptor<RunPhotoPayload>(predicate: #Predicate { $0.photoID == id })
            descriptor.fetchLimit = 1
            return try runDataAccess.withLock { _ in try context.fetch(descriptor).first?.data }
        }
    }

    /// Add photos to listed runs, after those the runs have already.
    func addPhotos(_ photos: [StoredPhoto]) throws {
        guard !photos.isEmpty else { return }
        try write { context in
            var nextPosition: [UUID: Int] = [:]
            for stored in photos {
                let workoutID = stored.photo.workoutID
                guard try Self.runRow(id: workoutID, in: context) != nil else {
                    throw WorkoutLibraryError.workoutMissing(workoutID)
                }
                let position = try nextPosition[workoutID]
                    ?? (Self.photoRows(workoutID: workoutID, in: context).last?.position ?? -1) + 1
                nextPosition[workoutID] = position + 1
                context.insert(RunPhotoRecord(stored.photo, position: position))
                context.insert(RunPhotoPayload(
                    photoID: stored.photo.id, workoutID: workoutID, data: stored.imageData
                ))
            }
        }
    }

    /// Delete one photo and its image.
    func deletePhoto(id: UUID) throws {
        try write { context in
            for row in try context.fetch(FetchDescriptor<RunPhotoRecord>(predicate: #Predicate { $0.photoID == id })) {
                context.delete(row)
            }
            var payloads = FetchDescriptor<RunPhotoPayload>(predicate: #Predicate { $0.photoID == id })
            payloads.propertiesToFetch = [\.photoID]
            for payload in try context.fetch(payloads) {
                context.delete(payload)
            }
        }
    }

    /// Delete the photos of runs that a save removes from the library.
    static func deletePhotos(ofWorkoutIDs ids: [UUID], in context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<RunPhotoRecord>(predicate: #Predicate { ids.contains($0.workoutID) })) {
            context.delete(row)
        }
        var payloads = FetchDescriptor<RunPhotoPayload>(predicate: #Predicate { ids.contains($0.workoutID) })
        payloads.propertiesToFetch = [\.photoID]
        for payload in try context.fetch(payloads) {
            context.delete(payload)
        }
    }

    private static func photoRows(workoutID: UUID, in context: ModelContext) throws -> [RunPhotoRecord] {
        try context.fetch(FetchDescriptor<RunPhotoRecord>(
            predicate: #Predicate { $0.workoutID == workoutID },
            sortBy: [SortDescriptor(\.position)]
        ))
    }
}
