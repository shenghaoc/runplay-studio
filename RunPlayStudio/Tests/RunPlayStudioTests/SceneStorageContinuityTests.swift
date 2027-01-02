import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The scene-storage selected-workout handoff: a valid ID restores that
/// workout, a stale or malformed ID falls back to no selection, an unreadable
/// one is remembered for the next launch, and an absent ID leaves the library's
/// normal startup choice alone.
@Suite final class SceneStorageContinuityTests {
    private let root: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SceneStorageContinuityTests-\(UUID().uuidString)", isDirectory: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(_ name: String) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: (0..<5).map { index in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index) * 10),
                    latitude: 37 + Double(index) * 0.0002,
                    longitude: -122,
                    distanceFromStartMeters: Double(index) * 22,
                    elapsedSeconds: Double(index) * 10
                )
            },
            summary: RunSummary(totalDistanceMeters: 88, totalElapsedSeconds: 40)
        )
    }

    private func startedAppState(_ workouts: [RunWorkout]) async throws -> AppState {
        let appState = try savedAppState(workouts)
        await appState.start()
        return appState
    }

    private func damageRun(_ id: UUID) throws {
        try SwiftDataWorkoutLibraryStore(rootURL: root).damageData(of: id)
    }

    private func savedAppState(_ workouts: [RunWorkout]) throws -> AppState {
        let store = SwiftDataWorkoutLibraryStore(rootURL: root)
        try store.save(WorkoutLibraryState(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ), writing: workouts)
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    @Test func testValidStoredIDSelectsThatWorkout() async throws {
        let first = makeWorkout("First")
        let second = makeWorkout("Second")
        let appState = try await startedAppState([first, second])

        await appState.restoreSelectedWorkoutFromStorage(second.id.uuidString)

        #expect(appState.selectedWorkout?.id == second.id)
        #expect(appState.workoutIDToRemember == second.id)
    }

    @Test func testStaleStoredIDFallsBackToNil() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        await appState.restoreSelectedWorkoutFromStorage(UUID().uuidString)

        #expect(appState.selectedWorkout == nil)
        #expect(appState.workoutIDToRemember == nil)
    }

    @Test func testMalformedStoredIDFallsBackToNil() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        await appState.restoreSelectedWorkoutFromStorage("not-a-uuid")

        #expect(appState.selectedWorkout == nil)
        #expect(appState.workoutIDToRemember == nil)
    }

    @Test func testAbsentStoredIDKeepsStartupSelection() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        await appState.restoreSelectedWorkoutFromStorage("")

        #expect(appState.selectedWorkout?.id == first.id)
    }

    /// The data goes bad after the library was listed.
    @Test func testFailedOpenKeepsTheStoredIDUntilAnotherSelection() async throws {
        let first = makeWorkout("First")
        let second = makeWorkout("Second")
        let appState = try await startedAppState([first, second])
        try damageRun(second.id)

        await appState.restoreSelectedWorkoutFromStorage(second.id.uuidString)

        #expect(appState.selectedWorkout == nil)
        #expect(appState.workoutIDToRemember == second.id)

        appState.selectWorkout(first, persistSelection: false)
        #expect(appState.workoutIDToRemember == first.id)
    }

    @Test func testWorkoutTheLibraryCannotReadKeepsTheStoredID() async throws {
        let first = makeWorkout("First")
        let second = makeWorkout("Second")
        let appState = try savedAppState([first, second])
        try damageRun(second.id)
        await appState.start()

        await appState.restoreSelectedWorkoutFromStorage(second.id.uuidString)

        #expect(appState.selectedWorkout == nil)
        #expect(appState.workoutIDToRemember == second.id)
    }

    @Test func testUnreadableLibraryKeepsTheStoredID() async throws {
        let first = makeWorkout("First")
        let folder = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: folder.appendingPathComponent("Library.store"))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: root)),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        #expect(appState.libraryLoadFailed)

        await appState.restoreSelectedWorkoutFromStorage(first.id.uuidString)

        #expect(appState.workoutIDToRemember == first.id)
    }

    @Test func testSelectionMadeDuringTheRestoreWins() async throws {
        let workouts = [makeWorkout("First"), makeWorkout("Second"), makeWorkout("Third")]
        let appState = try await startedAppState(workouts)

        // The restore runs up to its first suspension before the next line, so
        // the run is opening. A wait could miss it: the run can finish opening
        // before the test resumes.
        let restore = Task.immediate {
            await appState.restoreSelectedWorkoutFromStorage(workouts[1].id.uuidString)
        }
        #expect(appState.openingWorkoutID == workouts[1].id)
        await appState.openWorkoutAndWait(id: workouts[2].id, persistSelection: false)
        await restore.value

        #expect(appState.selectedWorkout?.id == workouts[2].id)
        #expect(appState.workoutIDToRemember == workouts[2].id)
    }

    /// The newer selection cannot be read, so it never replaces the stored ID.
    @Test func testStoredIDStaysUntilTheNewerSelectionSucceeds() async throws {
        let workouts = [makeWorkout("First"), makeWorkout("Second"), makeWorkout("Third")]
        let appState = try await startedAppState(workouts)
        try damageRun(workouts[2].id)

        let restore = Task.immediate {
            await appState.restoreSelectedWorkoutFromStorage(workouts[1].id.uuidString)
        }
        #expect(appState.openingWorkoutID == workouts[1].id)
        appState.openWorkout(id: workouts[2].id, persistSelection: false)
        let newerSelection = appState.openingTask
        #expect(appState.openingWorkoutID == workouts[2].id)
        #expect(appState.workoutIDToRemember == workouts[1].id, "the newer selection is still loading")
        await restore.value
        await newerSelection?.value

        #expect(appState.openingWorkoutID == nil)
        #expect(appState.workoutIDToRemember == workouts[1].id)

        appState.selectWorkout(workouts[0], persistSelection: false)
        #expect(appState.workoutIDToRemember == workouts[0].id)
    }
}
