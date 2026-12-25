import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Photos on a run's route, with a real library store in a temporary folder
/// and photo files that ImageIO wrote.
@Suite final class RunPhotosModelTests {
    private let tempDir: URL
    private let previewRoot: URL
    /// 5 Jul 2026 07:00:00 UTC.
    private static let start = Date(timeIntervalSince1970: 1_783_234_800)

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RunPhotosModelTests-\(UUID().uuidString)")
        previewRoot = tempDir.appendingPathComponent("previews")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    /// A run of one hour north from 1.3000° N, one point a minute.
    private func makeWorkout(name: String = "Run", utcOffset: Int? = nil) -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0...60 {
            let step = Double(index)
            points.append(RoutePoint(
                timestamp: Self.start.addingTimeInterval(step * 60),
                latitude: 1.3000 + step * 0.001,
                longitude: 103.8000,
                distanceFromStartMeters: step * 110,
                elapsedSeconds: step * 60
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: Self.start, recordedUTCOffsetSeconds: utcOffset),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 6_600, totalElapsedSeconds: 3_600)
        )
    }

    private func makeStore(_ workouts: [RunWorkout]) throws -> WorkoutLibraryStoreActor {
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        try store.save(WorkoutLibraryState(workoutIDs: workouts.map(\.id)), writing: workouts)
        return WorkoutLibraryStoreActor(store: store)
    }

    private func makeModel(_ store: WorkoutLibraryStoreActor?) -> RunPhotosModel {
        RunPhotosModel(store: store, previewRoot: previewRoot)
    }

    /// A photo taken at 07:20:00 UTC, 20 minutes into the run.
    private func photoDuringRun() throws -> Data {
        try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:20:00", offsetTimeOriginal: "+08:00")
    }

    private func previewFiles() -> [String] {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: previewRoot.path)) ?? []
        return folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(atPath: previewRoot.appendingPathComponent(folder).path)) ?? []
        }
    }

    // MARK: - Adding

    @Test func testAPhotoTakenDuringTheRunIsAddedAtThatPlace() async throws {
        let run = makeWorkout()
        let store = try makeStore([run])
        let model = makeModel(store)
        await model.show(workoutID: run.id)

        let outcome = await model.add([try photoDuringRun()], to: run)

        #expect(outcome.addedCount == 1)
        #expect(model.notice == nil)
        let photo = try #require(model.photos.first)
        #expect(photo.placement.basis == .time)
        #expect(photo.placement.distanceFromStartMeters == 20 * 110)
        #expect(photo.captureDate == Self.start.addingTimeInterval(20 * 60))
        #expect(try await store.photos(workoutID: run.id) == [photo])
        #expect(model.markers.map(\.id) == [photo.id])
        #expect(model.markers.first?.thumbnail != nil)
    }

    @Test func testAPhotoNearTheRouteIsAddedByItsPosition() async throws {
        let run = makeWorkout()
        let model = makeModel(try makeStore([run]))
        await model.show(workoutID: run.id)
        let data = try RunPhotoTestImages.data(gps: .init(latitude: 1.3300, longitude: 103.8002))

        await model.add([data], to: run)

        let photo = try #require(model.photos.first)
        #expect(photo.placement.basis == .location)
        #expect(photo.placement.distanceFromStartMeters == 30 * 110)
        #expect(photo.captureDate == nil)
    }

    /// The library keeps a copy without metadata, never the original bytes.
    @Test func testTheLibraryKeepsACopyWithoutMetadata() async throws {
        let run = makeWorkout()
        let store = try makeStore([run])
        let model = makeModel(store)
        await model.show(workoutID: run.id)
        let original = try RunPhotoTestImages.data(
            dateTimeOriginal: "2026:07:05 15:20:00",
            offsetTimeOriginal: "+08:00",
            gps: .init(latitude: 1.3200, longitude: 103.8000)
        )

        await model.add([original], to: run)

        let photo = try #require(model.photos.first)
        let stored = try #require(try await store.photoImageData(id: photo.id))
        #expect(stored != original)
        #expect(RunPhotoImageReader.prepare(stored)?.metadata == RunPhotoMetadata())
    }

    @Test func testPhotosThatDoNotFitAreReportedAndNotAdded() async throws {
        let run = makeWorkout()
        let store = try makeStore([run])
        let model = makeModel(store)
        await model.show(workoutID: run.id)
        let noMetadata = try RunPhotoTestImages.data()
        let yesterday = try RunPhotoTestImages.data(
            dateTimeOriginal: "2026:07:04 15:20:00", offsetTimeOriginal: "+08:00"
        )
        let noZone = try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:20:00")

        let outcome = await model.add(
            [noMetadata, yesterday, noZone, Data("not an image".utf8), nil, try photoDuringRun()],
            to: run
        )

        #expect(outcome.addedCount == 1)
        #expect(outcome.notPlaced == [.noLocationOrTime: 1, .outsideRunTime: 1, .timeZoneUnknown: 1])
        #expect(outcome.unreadableCount == 2)
        #expect(model.notice == outcome)
        #expect(try await store.photos(workoutID: run.id).count == 1)
    }

    /// A camera clock without a zone is read in the zone the run was
    /// recorded in.
    @Test func testAClockReadingUsesTheOffsetOfTheRun() async throws {
        let run = makeWorkout(utcOffset: 8 * 3_600)
        let model = makeModel(try makeStore([run]))
        await model.show(workoutID: run.id)
        let noZone = try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:20:00")

        let outcome = await model.add([noZone], to: run)

        #expect(outcome.addedCount == 1)
        #expect(model.photos.first?.placement.distanceFromStartMeters == 2_200.0)
    }

    @Test func testNothingIsAddedToARunThatIsNotShown() async throws {
        let run = makeWorkout()
        let other = makeWorkout(name: "Other")
        let store = try makeStore([run, other])
        let model = makeModel(store)
        await model.show(workoutID: run.id)

        let outcome = await model.add([try photoDuringRun()], to: other)

        #expect(outcome.isEmpty)
        #expect(try await store.photos(workoutID: other.id).isEmpty)
    }

    @Test func testWithoutALibraryPhotosCannotBeAdded() async throws {
        let run = makeWorkout()
        let model = makeModel(nil)
        await model.show(workoutID: run.id)

        #expect(!model.canAddPhotos)
        #expect(await model.add([try photoDuringRun()], to: run).isEmpty)
    }

    // MARK: - Showing and removing

    @Test func testShowingARunLoadsItsPhotosAndAnotherRunClearsThem() async throws {
        let run = makeWorkout()
        let other = makeWorkout(name: "Other")
        let store = try makeStore([run, other])
        let first = makeModel(store)
        await first.show(workoutID: run.id)
        await first.add([try photoDuringRun()], to: run)

        let model = makeModel(store)
        await model.show(workoutID: run.id)
        #expect(model.photos.count == 1)
        #expect(model.markers.first?.thumbnail != nil)

        await model.show(workoutID: other.id)
        #expect(model.photos.isEmpty)
        #expect(model.markers.isEmpty)

        await model.show(workoutID: nil)
        #expect(!model.canAddPhotos)
    }

    @Test func testRemovingAPhotoDeletesItFromTheLibrary() async throws {
        let run = makeWorkout()
        let store = try makeStore([run])
        let model = makeModel(store)
        await model.show(workoutID: run.id)
        await model.add([try photoDuringRun()], to: run)
        let photo = try #require(model.photos.first)

        await model.remove(photoID: photo.id)

        #expect(model.photos.isEmpty)
        #expect(model.markers.isEmpty)
        #expect(try await store.photos(workoutID: run.id).isEmpty)
        #expect(try await store.photoImageData(id: photo.id) == nil)
    }

    // MARK: - Quick Look

    @Test func testQuickLookGetsTemporaryCopiesInRouteOrder() async throws {
        let run = makeWorkout()
        let model = makeModel(try makeStore([run]))
        await model.show(workoutID: run.id)
        let later = try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:40:00", offsetTimeOriginal: "+08:00")
        await model.add([later, try photoDuringRun()], to: run)
        let laterPhoto = try #require(model.photos.first)

        await model.openPreview(photoID: laterPhoto.id)

        #expect(model.previewURLs.count == 2)
        // The photo at 20 minutes comes before the one at 40 minutes.
        #expect(model.previewURL == model.previewURLs.last)
        #expect(previewFiles().count == 2)
        for url in model.previewURLs {
            #expect(RunPhotoImageReader.prepare(try Data(contentsOf: url)) != nil)
        }
    }

    @Test func testClosingQuickLookRemovesTheCopies() async throws {
        let run = makeWorkout()
        let model = makeModel(try makeStore([run]))
        await model.show(workoutID: run.id)
        await model.add([try photoDuringRun()], to: run)
        await model.openPreview(photoID: try #require(model.photos.first).id)
        #expect(previewFiles().count == 1)

        // Quick Look sets the binding to nil when the user closes it.
        model.previewURL = nil
        model.previewDidChange()

        #expect(previewFiles().isEmpty)
        #expect(model.previewURLs.isEmpty)
    }

    @Test func testAnotherRunClosesQuickLookAndRemovesTheCopies() async throws {
        let run = makeWorkout()
        let model = makeModel(try makeStore([run]))
        await model.show(workoutID: run.id)
        await model.add([try photoDuringRun()], to: run)
        await model.openPreview(photoID: try #require(model.photos.first).id)

        await model.show(workoutID: nil)

        #expect(model.previewURL == nil)
        #expect(previewFiles().isEmpty)
    }

    @Test func testCopiesOfAnEarlierLaunchAreRemoved() throws {
        let stale = previewRoot.appendingPathComponent(RunPhotosModel.previewFolderPrefix + "old")
        let other = previewRoot.appendingPathComponent("Something-Else")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: stale.appendingPathComponent("Photo.jpg"))

        RunPhotosModel.removeStalePreviews(in: previewRoot)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: - With the run

    private func makeApp(_ workouts: [RunWorkout]) async throws -> (AppState, UndoManager) {
        let appState = AppState(
            storeActor: try makeStore(workouts),
            importService: nil,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let manager = UndoManager()
        manager.groupsByEvent = false
        appState.libraryUndo.undoManager = manager
        return (appState, manager)
    }

    @Test func testDeletingTheRunDeletesItsPhotos() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout()
        let (appState, _) = try await makeApp([kept, run])
        let store = try #require(appState.storeActor)
        await appState.runPhotos.show(workoutID: run.id)
        await appState.runPhotos.add([try photoDuringRun()], to: run)
        let photo = try #require(appState.runPhotos.photos.first)

        #expect(await appState.deleteWorkout(id: run.id))

        #expect(try await store.photos(workoutID: run.id).isEmpty)
        #expect(try await store.photoImageData(id: photo.id) == nil)
    }

    /// Undo of a deletion brings the run's photos back with it.
    @Test func testAnUndoneDeleteBringsThePhotosBack() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout()
        let (appState, manager) = try await makeApp([kept, run])
        let store = try #require(appState.storeActor)
        await appState.runPhotos.show(workoutID: run.id)
        await appState.runPhotos.add([try photoDuringRun()], to: run)
        let photo = try #require(appState.runPhotos.photos.first)
        let image = try await store.photoImageData(id: photo.id)
        #expect(await appState.deleteWorkout(id: run.id))

        manager.undo()
        await appState.libraryUndo.waitForSteps()

        #expect(try await store.photos(workoutID: run.id) == [photo])
        #expect(try await store.photoImageData(id: photo.id) == image)
    }
}
