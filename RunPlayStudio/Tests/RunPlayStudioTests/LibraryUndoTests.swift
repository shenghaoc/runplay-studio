import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Undo and redo of library edits, through a real `UndoManager` and a real
/// library store in a temporary folder.
@Suite final class LibraryUndoTests {
    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryUndoTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeWorkout(name: String) -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0...10 {
            let step = Double(index)
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + step * 100),
                latitude: 37.0 + step * 0.0001,
                longitude: -122.0 + step * 0.0001,
                altitudeMeters: 100 + step,
                distanceFromStartMeters: 500 * step,
                elapsedSeconds: 180 * step
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_800)
        )
    }

    /// An app on a saved library of `workouts`, with an undo manager that
    /// makes one group for each recorded edit, as the window's manager does
    /// for each user event.
    private func makeApp(_ workouts: [RunWorkout]) async throws -> (AppState, UndoManager) {
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        try store.save(
            WorkoutLibraryState(workoutIDs: workouts.map(\.id), selectedWorkoutID: workouts.first?.id),
            writing: workouts
        )
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: nil,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let manager = UndoManager()
        manager.groupsByEvent = false
        appState.libraryUndo.undoManager = manager
        return (appState, manager)
    }

    /// A second app on the same folder: what the library holds on disk.
    private func reloadedApp() async -> AppState {
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir)),
            importService: nil,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        return appState
    }

    private func undo(_ manager: UndoManager, in appState: AppState) async {
        manager.undo()
        await appState.libraryUndo.waitForSteps()
    }

    private func redo(_ manager: UndoManager, in appState: AppState) async {
        manager.redo()
        await appState.libraryUndo.waitForSteps()
    }

    // MARK: - Name and notes

    @Test func testRenameIsUndoneAndRedone() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization

        #expect(await organization.updateWorkoutMetadata(workoutID: run.id, name: "Race day", notes: nil))
        #expect(manager.undoActionName == "Rename Run")

        await undo(manager, in: appState)
        #expect(appState.workout(id: run.id)?.metadata.name == "Morning")
        #expect(manager.redoActionName == "Rename Run")

        await redo(manager, in: appState)
        #expect(appState.workout(id: run.id)?.metadata.name == "Race day")
        #expect(await reloadedApp().workout(id: run.id)?.metadata.name == "Race day")
    }

    @Test func testNotesAreUndone() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])

        #expect(await appState.libraryOrganization.updateWorkoutMetadata(
            workoutID: run.id, name: "Morning", notes: "Felt strong"
        ))
        #expect(manager.undoActionName == "Edit Run Details")

        await undo(manager, in: appState)

        #expect(appState.workout(id: run.id)?.metadata.notes == nil)
        #expect(await reloadedApp().workout(id: run.id)?.metadata.notes == nil)
    }

    @Test func testAnEditThatChangesNothingIsNotRecorded() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])

        #expect(await appState.libraryOrganization.updateWorkoutMetadata(workoutID: run.id, name: "Morning", notes: nil))
        #expect(await appState.libraryOrganization.setFavorite(false, workoutID: run.id))

        #expect(!manager.canUndo)
    }

    // MARK: - Favourite

    @Test func testFavouriteIsUndoneAndRedone() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization

        #expect(await organization.setFavorite(true, workoutID: run.id))
        #expect(manager.undoActionName == "Add to Favourites")

        await undo(manager, in: appState)
        #expect(!organization.favoriteWorkoutIDs.contains(run.id))

        await redo(manager, in: appState)
        #expect(organization.favoriteWorkoutIDs.contains(run.id))
        #expect(await reloadedApp().libraryOrganization.favoriteWorkoutIDs.contains(run.id))
    }

    // MARK: - Tags

    @Test func testTagsOfOneRunAreUndone() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization
        let race = try #require(await organization.createTag(name: "Race", color: .red))

        #expect(await organization.setTags([race.id], forWorkoutID: run.id))
        await undo(manager, in: appState)
        #expect(appState.workoutLibrary.entry(for: run.id)?.tagIDs == [])

        await redo(manager, in: appState)
        #expect(appState.workoutLibrary.entry(for: run.id)?.tagIDs == [race.id])
    }

    /// One tag edit of several runs is one step, and each run gets back the
    /// tags it had, which differ between the runs.
    @Test func testTagsOfSeveralRunsAreUndoneInOneStep() async throws {
        let first = makeWorkout(name: "First")
        let second = makeWorkout(name: "Second")
        let (appState, manager) = try await makeApp([first, second])
        let organization = appState.libraryOrganization
        let race = try #require(await organization.createTag(name: "Race", color: .red))
        let hills = try #require(await organization.createTag(name: "Hills", color: .green))
        #expect(await organization.setTags([hills.id], forWorkoutID: second.id, recordsUndo: false))

        #expect(await organization.updateTags(
            workoutIDs: [first.id, second.id], addTagIDs: [race.id], removeTagIDs: [hills.id]
        ))
        #expect(appState.workoutLibrary.entry(for: second.id)?.tagIDs == [race.id])

        await undo(manager, in: appState)

        #expect(appState.workoutLibrary.entry(for: first.id)?.tagIDs == [])
        #expect(appState.workoutLibrary.entry(for: second.id)?.tagIDs == [hills.id])
        #expect(!manager.canUndo)

        await redo(manager, in: appState)
        #expect(appState.workoutLibrary.entry(for: first.id)?.tagIDs == [race.id])
        #expect(appState.workoutLibrary.entry(for: second.id)?.tagIDs == [race.id])
    }

    // MARK: - Delete

    /// Undo brings the whole run back: route, name, notes, tags, favourite.
    @Test func testAnUndoneDeleteBringsBackTheWholeRun() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout(name: "Deleted")
        let (appState, manager) = try await makeApp([kept, run])
        let organization = appState.libraryOrganization
        let race = try #require(await organization.createTag(name: "Race", color: .red))
        #expect(await organization.updateWorkoutMetadata(
            workoutID: run.id, name: "Deleted", notes: "Keep this", recordsUndo: false
        ))
        #expect(await organization.setTags([race.id], forWorkoutID: run.id, recordsUndo: false))
        #expect(await organization.setFavorite(true, workoutID: run.id, recordsUndo: false))

        #expect(await appState.deleteWorkout(id: run.id))
        #expect(appState.workout(id: run.id) == nil)
        #expect(await reloadedApp().workout(id: run.id) == nil)
        #expect(manager.undoActionName == "Delete Run")

        await undo(manager, in: appState)

        #expect(appState.workouts.map(\.id).contains(run.id))
        #expect(appState.libraryWorkoutIDs.contains(run.id))
        let onDisk = await reloadedApp()
        let restored = try #require(await onDisk.loadWorkout(id: run.id))
        #expect(restored.routePoints == run.routePoints)
        #expect(restored.metadata.name == "Deleted")
        #expect(restored.metadata.notes == "Keep this")
        #expect(onDisk.libraryOrganization.favoriteWorkoutIDs.contains(run.id))
        #expect(onDisk.workoutLibrary.entry(for: run.id)?.tagIDs == [race.id])
    }

    @Test func testARedoneDeleteRemovesTheRunAgain() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout(name: "Deleted")
        let (appState, manager) = try await makeApp([kept, run])

        #expect(await appState.deleteWorkout(id: run.id))
        await undo(manager, in: appState)
        await redo(manager, in: appState)

        #expect(appState.workout(id: run.id) == nil)
        #expect(await reloadedApp().workout(id: run.id) == nil)

        await undo(manager, in: appState)
        #expect(await reloadedApp().workout(id: run.id) != nil)
    }

    /// Steps come back in order: the delete first, then the edit before it.
    @Test func testEditsAreUndoneInReverseOrder() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([kept, run])

        #expect(await appState.libraryOrganization.updateWorkoutMetadata(workoutID: run.id, name: "Race day", notes: nil))
        #expect(await appState.deleteWorkout(id: run.id))

        manager.undo()
        manager.undo()
        await appState.libraryUndo.waitForSteps()

        #expect(appState.workout(id: run.id)?.metadata.name == "Morning")
        #expect(!appState.showingError)
    }

    /// A deleted run lives in the undo history only: when the history is
    /// cleared, nothing keeps it.
    @Test func testADeletedRunIsGoneWithTheUndoHistory() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout(name: "Deleted")
        let (appState, manager) = try await makeApp([kept, run])

        #expect(await appState.deleteWorkout(id: run.id))
        appState.libraryUndo.forgetAll()

        #expect(!manager.canUndo)
        #expect(await reloadedApp().workout(id: run.id) == nil)
    }

    @Test func testDeletingADemoIsNotRecorded() async throws {
        let (appState, manager) = try await makeApp([])
        let demo = try #require(appState.workouts.first)

        #expect(await appState.deleteWorkout(id: demo.id))

        #expect(!manager.canUndo)
    }

    // MARK: - Failure

    /// A deleted tag cannot come back, so the edits that name it are dropped.
    @Test func testDeletingATagClearsTheHistory() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization
        let race = try #require(await organization.createTag(name: "Race", color: .red))
        #expect(await organization.setTags([race.id], forWorkoutID: run.id))
        #expect(manager.canUndo)

        #expect(await organization.deleteTag(id: race.id))

        #expect(!manager.canUndo)
    }

    @Test func testAFailedStepClearsTheHistoryAndTellsTheUser() async throws {
        let model = LibraryUndoModel()
        let manager = UndoManager()
        manager.groupsByEvent = false
        model.undoManager = manager
        var failures = 0
        model.onFailure = { failures += 1 }
        model.record("First", undo: { true }, redo: { true })
        model.record("Second", undo: { false }, redo: { true })

        manager.undo()
        await model.waitForSteps()

        #expect(failures == 1)
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
    }

    @Test func testStepsRunInTheOrderOfTheCommands() async throws {
        let model = LibraryUndoModel()
        let manager = UndoManager()
        manager.groupsByEvent = false
        model.undoManager = manager
        var order: [String] = []
        model.record("First", undo: {
            order.append("undo first")
            return true
        }, redo: { true })
        model.record("Second", undo: {
            try? await Task.sleep(for: .milliseconds(20))
            order.append("undo second")
            return true
        }, redo: { true })

        manager.undo()
        manager.undo()
        await model.waitForSteps()

        #expect(order == ["undo second", "undo first"])
    }

    @Test func testWithoutAnUndoManagerNothingIsRecorded() async throws {
        let model = LibraryUndoModel()

        model.record("Edit", undo: { true }, redo: { true })
        await model.waitForSteps()
    }
}
