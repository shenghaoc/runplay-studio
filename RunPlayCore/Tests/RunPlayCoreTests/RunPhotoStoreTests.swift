import Foundation
import SwiftData
import Testing
@testable import RunPlayCore

/// The photos of the library's runs in the SwiftData store.
@Suite final class RunPhotoStoreTests {
    private let tempDir: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RunPhotoStoreTests-\(UUID().uuidString)")
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeWorkout() -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0...10 {
            let step = Double(index)
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + step * 100),
                latitude: 37.0 + step * 0.0001,
                longitude: -122.0,
                distanceFromStartMeters: 500 * step,
                elapsedSeconds: 180 * step
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Run", startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_800)
        )
    }

    private func saveLibrary(_ workouts: [RunWorkout]) throws {
        try store.save(WorkoutLibraryState(workoutIDs: workouts.map(\.id)), writing: workouts)
    }

    private func stored(for workout: RunWorkout, distance: Double = 500, bytes: UInt8 = 1)
        -> SwiftDataWorkoutLibraryStore.StoredPhoto {
        .init(
            photo: RunPhoto(
                workoutID: workout.id,
                captureDate: Date(timeIntervalSince1970: 1_000_100),
                placement: RunPhotoPlacement(
                    distanceFromStartMeters: distance, latitude: 37.0001, longitude: -122.0, basis: .time
                )
            ),
            imageData: Data(repeating: bytes, count: 64)
        )
    }

    private func rowCounts() throws -> (records: Int, payloads: Int) {
        let context = try store.makeContext()
        return (
            try context.fetchCount(FetchDescriptor<RunPhotoRecord>()),
            try context.fetchCount(FetchDescriptor<RunPhotoPayload>())
        )
    }

    @Test func testAddedPhotosAreListedInOrderWithTheirValues() throws {
        let run = makeWorkout()
        try saveLibrary([run])
        let first = stored(for: run, distance: 1_500, bytes: 1)
        let second = stored(for: run, distance: 500, bytes: 2)

        try store.addPhotos([first])
        try store.addPhotos([second])

        #expect(try store.photos(workoutID: run.id) == [first.photo, second.photo])
        #expect(try store.photoImageData(id: second.photo.id) == second.imageData)
    }

    @Test func testAPhotoOfAnotherRunIsNotListed() throws {
        let run = makeWorkout()
        let other = makeWorkout()
        try saveLibrary([run, other])
        try store.addPhotos([stored(for: other)])

        #expect(try store.photos(workoutID: run.id).isEmpty)
    }

    @Test func testAPhotoCannotBeAddedToARunTheLibraryDoesNotList() throws {
        let run = makeWorkout()
        try saveLibrary([run])
        let stranger = makeWorkout()

        #expect(throws: WorkoutLibraryError.self) {
            try store.addPhotos([stored(for: run), stored(for: stranger)])
        }
        // One save: the photo of the listed run was not written either.
        #expect(try rowCounts() == (0, 0))
    }

    @Test func testDeletingAPhotoRemovesItsRowAndItsImage() throws {
        let run = makeWorkout()
        try saveLibrary([run])
        let kept = stored(for: run, bytes: 1)
        let removed = stored(for: run, bytes: 2)
        try store.addPhotos([kept, removed])

        try store.deletePhoto(id: removed.photo.id)

        #expect(try store.photos(workoutID: run.id) == [kept.photo])
        #expect(try store.photoImageData(id: removed.photo.id) == nil)
        #expect(try rowCounts() == (1, 1))
    }

    /// The save that removes a run from the library removes its photos.
    @Test func testDeletingARunDeletesItsPhotos() async throws {
        let run = makeWorkout()
        let kept = makeWorkout()
        try saveLibrary([run, kept])
        let keptPhoto = stored(for: kept)
        try store.addPhotos([stored(for: run), stored(for: run), keptPhoto])
        let actor = WorkoutLibraryStoreActor(store: store)

        try await actor.deleteWorkout(id: run.id, newSelectedID: nil)

        #expect(try await actor.photos(workoutID: run.id).isEmpty)
        #expect(try await actor.photos(workoutID: kept.id) == [keptPhoto.photo])
        #expect(try rowCounts() == (1, 1))
    }

    @Test func testTheActorAddsReadsAndDeletes() async throws {
        let run = makeWorkout()
        try saveLibrary([run])
        let actor = WorkoutLibraryStoreActor(store: store)
        let photo = stored(for: run)

        try await actor.addPhotos([photo])
        #expect(try await actor.photoImageData(id: photo.photo.id) == photo.imageData)

        try await actor.deletePhoto(id: photo.photo.id)
        #expect(try await actor.photos(workoutID: run.id).isEmpty)
    }

    /// A library saved before photos existed has no photo tables. SwiftData
    /// adds them when the store opens: the runs stay and photos can be added.
    @Test func testALibrarySavedWithoutPhotoTablesOpensAndTakesPhotos() throws {
        let run = makeWorkout()
        let storeURL = tempDir.appendingPathComponent("Library.store", isDirectory: false)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try Self.saveWithoutPhotoTables(run, at: storeURL)

        #expect(try store.loadState()?.workoutIDs == [run.id])
        #expect(try store.loadWorkout(id: run.id).routePoints == run.routePoints)
        #expect(try store.photos(workoutID: run.id).isEmpty)

        let photo = stored(for: run)
        try store.addPhotos([photo])
        #expect(try store.photos(workoutID: run.id) == [photo.photo])
    }

    /// Writes one run with the schema the library had before photos.
    private static func saveWithoutPhotoTables(_ run: RunWorkout, at storeURL: URL) throws {
        let schema = Schema([
            LibraryRecord.self, RunRecord.self, RunPayload.self,
            TagRecord.self, TagAssignmentRecord.self, SmartCollectionRecord.self,
            RouteGroupRecord.self, RouteGroupAssignmentRecord.self,
        ])
        let configuration = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: configuration))
        let row = RunRecord(workoutID: run.id, position: 0)
        try row.update(from: WorkoutSummary(run))
        context.insert(row)
        context.insert(RunPayload(workoutID: run.id, data: try JSONEncoder().encode(run)))
        context.insert(LibraryRecord())
        try context.save()
    }
}
