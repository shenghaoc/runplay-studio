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

        try await organization.updateWorkoutMetadata(workoutID: run.id, name: "Race day", notes: nil)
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

        try await appState.libraryOrganization.updateWorkoutMetadata(
            workoutID: run.id, name: "Morning", notes: "Felt strong"
        )
        #expect(manager.undoActionName == "Edit Run Details")

        await undo(manager, in: appState)

        #expect(appState.workout(id: run.id)?.metadata.notes == nil)
        #expect(await reloadedApp().workout(id: run.id)?.metadata.notes == nil)
    }

    @Test func testAnEditThatChangesNothingIsNotRecorded() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])

        try await appState.libraryOrganization.updateWorkoutMetadata(workoutID: run.id, name: "Morning", notes: nil)
        #expect(await appState.libraryOrganization.setFavorite(false, workoutID: run.id))

        #expect(!manager.canUndo)
    }

    /// An import takes the name from the file as it is, and that can be longer
    /// than the limit for a name that the user types.
    @Test func testUndoGivesBackANameThatIsTooLongToType() async throws {
        let longName = String(repeating: "a", count: 300) + " "
        let run = makeWorkout(name: longName)
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization
        await #expect(throws: WorkoutLibraryStoreError.self) {
            try await organization.updateWorkoutMetadata(workoutID: run.id, name: longName + "b", notes: nil)
        }
        try await organization.updateWorkoutMetadata(workoutID: run.id, name: "Short", notes: nil)

        await undo(manager, in: appState)

        #expect(appState.workout(id: run.id)?.metadata.name == longName)
        #expect(manager.canRedo)
        #expect(await reloadedApp().workout(id: run.id)?.metadata.name == longName)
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
        #expect(await organization.setTags([hills.id], forWorkoutID: second.id))
        appState.libraryUndo.forgetAll()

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

    /// The tag sheet accepts a second edit while the first one saves. Undo of
    /// the second gives back what the first one saved.
    @Test func testEditsAtTheSameTimeAreRecordedOneAfterAnother() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization
        let race = try #require(await organization.createTag(name: "Race", color: .red))
        let hills = try #require(await organization.createTag(name: "Hills", color: .green))

        let first = Task { await organization.setTags([race.id], forWorkoutID: run.id) }
        let second = Task { await organization.setTags([hills.id], forWorkoutID: run.id) }
        #expect(await first.value)
        #expect(await second.value)

        await undo(manager, in: appState)
        #expect(appState.workoutLibrary.entry(for: run.id)?.tagIDs == [race.id])
        await undo(manager, in: appState)
        #expect(appState.workoutLibrary.entry(for: run.id)?.tagIDs == [])
    }

    /// Undo asked for while a newer edit still saves takes back the older
    /// edit, and must not write over the newer one.
    @Test func testAStepDoesNotOverwriteANewerEdit() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        let organization = appState.libraryOrganization
        try await organization.updateWorkoutMetadata(workoutID: run.id, name: "First", notes: nil)

        let newer = Task { try await organization.updateWorkoutMetadata(workoutID: run.id, name: "Second", notes: nil) }
        await Task.yield()
        manager.undo()
        try await newer.value
        await appState.libraryUndo.waitForSteps()

        #expect(appState.workout(id: run.id)?.metadata.name == "Second")
        #expect(await reloadedApp().workout(id: run.id)?.metadata.name == "Second")
    }

    // MARK: - Delete

    /// A deleted run does not come back, so the edits that name it are dropped.
    @Test func testDeletingARunClearsTheHistory() async throws {
        let kept = makeWorkout(name: "Kept")
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([kept, run])
        try await appState.libraryOrganization.updateWorkoutMetadata(workoutID: run.id, name: "Race day", notes: nil)
        #expect(await appState.libraryOrganization.setFavorite(true, workoutID: kept.id))
        #expect(manager.canUndo)

        await appState.deleteWorkout(id: run.id)

        #expect(appState.workout(id: run.id) == nil)
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
        #expect(await reloadedApp().workout(id: run.id) == nil)
    }

    /// The history is cleared only when the run is really gone.
    @Test func testADeletionThatDoesNotStartKeepsTheHistory() async throws {
        let run = makeWorkout(name: "Morning")
        let (appState, manager) = try await makeApp([run])
        #expect(await appState.libraryOrganization.setFavorite(true, workoutID: run.id))

        appState.operationState = .deleting(workoutID: run.id)
        await appState.deleteWorkout(id: run.id)
        appState.operationState = .idle

        #expect(appState.workout(id: run.id) != nil)
        #expect(manager.canUndo)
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

    /// Two quick Undo commands: when the first fails, the second must not
    /// change the library, because nothing could redo it.
    @Test func testAStepThatWaitsDoesNotRunAfterAFailure() async throws {
        let model = LibraryUndoModel()
        let manager = UndoManager()
        manager.groupsByEvent = false
        model.undoManager = manager
        var failures = 0
        var firstWasUndone = false
        model.onFailure = { failures += 1 }
        model.record("First", undo: {
            firstWasUndone = true
            return true
        }, redo: { true })
        model.record("Second", undo: { false }, redo: { true })

        manager.undo()
        manager.undo()
        await model.waitForSteps()

        #expect(!firstWasUndone)
        #expect(failures == 1)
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

extension LibraryOrganizationModel {
    /// Sets both texts.
    func updateWorkoutMetadata(workoutID: UUID, name: String?, notes: String?) async throws {
        try await updateWorkoutMetadata(workoutID: workoutID) { metadata in
            metadata.name = name
            metadata.notes = notes
        }
    }
}
