import CoreGraphics
import Foundation
import Observation
import RunPlayCore

/// A photo marker on the route map.
struct RouteMapPhotoMarker: Identifiable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let distanceFromStartMeters: Double
    /// Nil until the thumbnail has been decoded.
    let thumbnail: CGImage?
}

/// The photos of the run on screen: adds them, shows them on the map and
/// opens them in Quick Look.
///
/// Photos belong to library runs. Reading, placing and downscaling a photo
/// happens off the main actor.
@MainActor
@Observable
final class RunPhotosModel {
    /// One thing the user chose to add: the original data of a photo, or
    /// nothing when the item could not be loaded.
    typealias Input = Data?

    private(set) var workoutID: UUID?
    private(set) var photos: [RunPhoto] = []
    /// The map's markers, rebuilt only when photos or thumbnails change.
    private(set) var markers: [RouteMapPhotoMarker] = []
    private(set) var isAdding = false
    /// The outcome of the last add, while the user still has to see it.
    var notice: RunPhotoImportOutcome?
    /// The file Quick Look shows; nil closes the preview.
    var previewURL: URL?
    private(set) var previewURLs: [URL] = []

    @ObservationIgnored private let store: WorkoutLibraryStoreActor?
    @ObservationIgnored private let previewRoot: URL
    @ObservationIgnored private var thumbnails: [UUID: CGImage] = [:]
    @ObservationIgnored private var previewFolder: URL?

    nonisolated static let previewFolderPrefix = "RunPlayStudio-Photos-"

    init(store: WorkoutLibraryStoreActor?, previewRoot: URL = FileManager.default.temporaryDirectory) {
        self.store = store
        self.previewRoot = previewRoot
    }

    var canAddPhotos: Bool { store != nil && workoutID != nil }

    // MARK: - Showing a run

    /// Shows the photos of a library run, or none for any other run.
    func show(workoutID newID: UUID?) async {
        guard newID != workoutID else { return }
        workoutID = newID
        photos = []
        thumbnails = [:]
        markers = []
        closePreview()
        guard let newID, let store else { return }
        let loaded = (try? await store.photos(workoutID: newID)) ?? []
        guard workoutID == newID else { return }
        photos = loaded
        rebuildMarkers()
        await loadThumbnails(for: loaded, workoutID: newID)
    }

    private func loadThumbnails(for photos: [RunPhoto], workoutID: UUID) async {
        guard let store else { return }
        for photo in photos where thumbnails[photo.id] == nil {
            guard let data = try? await store.photoImageData(id: photo.id) else { continue }
            let image = await Self.decodeThumbnail(data)
            guard self.workoutID == workoutID else { return }
            thumbnails[photo.id] = image
            rebuildMarkers()
        }
    }

    @concurrent
    private static func decodeThumbnail(_ data: Data) async -> CGImage? {
        RunPhotoImageReader.thumbnail(fromStored: data)
    }

    private func rebuildMarkers() {
        markers = photos.map { photo in
            RouteMapPhotoMarker(
                id: photo.id,
                latitude: photo.placement.latitude,
                longitude: photo.placement.longitude,
                distanceFromStartMeters: photo.placement.distanceFromStartMeters,
                thumbnail: thumbnails[photo.id]
            )
        }
    }

    // MARK: - Adding

    /// Adds the photos that have a place on the run's route, and reports the
    /// others in `notice`.
    @discardableResult
    func add(_ inputs: [Input], to workout: RunWorkout) async -> RunPhotoImportOutcome {
        guard let store, workout.id == workoutID, !inputs.isEmpty else { return RunPhotoImportOutcome() }
        isAdding = true
        defer { isAdding = false }
        let prepared = await Self.prepare(
            inputs,
            workoutID: workout.id,
            routePoints: workout.routePoints,
            recordedUTCOffsetSeconds: workout.metadata.recordedUTCOffsetSeconds
        )
        var outcome = prepared.outcome
        if !prepared.photos.isEmpty {
            do {
                try await store.addPhotos(prepared.photos)
                outcome.addedCount = prepared.photos.count
            } catch {
                outcome.saveError = error.localizedDescription
            }
        }
        if outcome.addedCount > 0, workoutID == workout.id {
            photos.append(contentsOf: prepared.photos.map(\.photo))
            rebuildMarkers()
            await loadThumbnails(for: prepared.photos.map(\.photo), workoutID: workout.id)
        }
        if outcome.needsNotice { notice = outcome }
        return outcome
    }

    nonisolated private struct PreparedBatch: Sendable {
        var photos: [SwiftDataWorkoutLibraryStore.StoredPhoto] = []
        var outcome = RunPhotoImportOutcome()
    }

    @concurrent
    private static func prepare(
        _ inputs: [Input],
        workoutID: UUID,
        routePoints: [RoutePoint],
        recordedUTCOffsetSeconds: Int?
    ) async -> PreparedBatch {
        var batch = PreparedBatch()
        for input in inputs {
            guard let input, let prepared = RunPhotoImageReader.prepare(input) else {
                batch.outcome.unreadableCount += 1
                continue
            }
            let result = RunPhotoPlacer.place(
                prepared.metadata, on: routePoints, recordedUTCOffsetSeconds: recordedUTCOffsetSeconds
            )
            switch result {
            case .placed(let placement, let captureDate):
                let photo = RunPhoto(workoutID: workoutID, captureDate: captureDate, placement: placement)
                batch.photos.append(.init(photo: photo, imageData: prepared.imageData))
            case .notPlaced(let failure):
                batch.outcome.notPlaced[failure, default: 0] += 1
            }
        }
        return batch
    }

    // MARK: - Removing

    func remove(photoID: UUID) async {
        guard let store else { return }
        do {
            try await store.deletePhoto(id: photoID)
        } catch {
            var outcome = RunPhotoImportOutcome()
            outcome.saveError = error.localizedDescription
            notice = outcome
            return
        }
        photos.removeAll { $0.id == photoID }
        thumbnails[photoID] = nil
        rebuildMarkers()
        closePreview()
    }

    // MARK: - Quick Look

    /// Opens a photo in Quick Look, with the run's other photos beside it.
    ///
    /// Quick Look reads files, so the library's copies are written to a
    /// temporary folder. `closePreview()` removes it.
    func openPreview(photoID: UUID) async {
        guard let store, let workoutID else { return }
        let folder = previewRoot.appendingPathComponent(
            Self.previewFolderPrefix + UUID().uuidString, isDirectory: true
        )
        var urls: [URL] = []
        var selected: URL?
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, photo) in photos.sorted(by: Self.routeOrder).enumerated() {
                guard let data = try await store.photoImageData(id: photo.id) else { continue }
                let name = studioLocalized("Photo \(index + 1) at \(DisplayFormatter.formatDistanceKm(photo.placement.distanceFromStartMeters))")
                let url = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".jpg")
                try data.write(to: url)
                urls.append(url)
                if photo.id == photoID { selected = url }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        guard self.workoutID == workoutID, let selected else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        closePreview()
        previewFolder = folder
        previewURLs = urls
        previewURL = selected
    }

    /// Closes Quick Look and removes the temporary copies it showed.
    func closePreview() {
        previewURL = nil
        previewURLs = []
        if let previewFolder {
            try? FileManager.default.removeItem(at: previewFolder)
        }
        previewFolder = nil
    }

    /// Removes the copies when Quick Look was closed by the user.
    func previewDidChange() {
        if previewURL == nil { closePreview() }
    }

    /// Removes preview folders that an earlier launch left behind.
    nonisolated static func removeStalePreviews(in root: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(previewFolderPrefix) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    nonisolated private static func routeOrder(_ first: RunPhoto, _ second: RunPhoto) -> Bool {
        first.placement.distanceFromStartMeters < second.placement.distanceFromStartMeters
    }

    // MARK: - Undo of a deleted run

    /// The photos of a run with their images, as Undo brings them back.
    func storedPhotos(workoutID: UUID) async -> [SwiftDataWorkoutLibraryStore.StoredPhoto] {
        guard let store, let photos = try? await store.photos(workoutID: workoutID) else { return [] }
        var stored: [SwiftDataWorkoutLibraryStore.StoredPhoto] = []
        for photo in photos {
            if let data = try? await store.photoImageData(id: photo.id) {
                stored.append(.init(photo: photo, imageData: data))
            }
        }
        return stored
    }

    /// Saves the photos of a run that Undo has brought back.
    func restore(_ stored: [SwiftDataWorkoutLibraryStore.StoredPhoto]) async -> Bool {
        guard !stored.isEmpty else { return true }
        guard let store else { return false }
        do {
            try await store.addPhotos(stored)
        } catch {
            return false
        }
        if let first = stored.first, first.photo.workoutID == workoutID {
            let shown = workoutID
            workoutID = nil
            await show(workoutID: shown)
        }
        return true
    }
}
