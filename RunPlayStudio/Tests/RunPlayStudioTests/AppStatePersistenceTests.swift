import Foundation
import Synchronization
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite final class AppStatePersistenceTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStatePersistenceTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeStore() -> FileWorkoutLibraryStore {
        FileWorkoutLibraryStore(rootURL: tempDir)
    }

    private func makeStoreActor(store: FileWorkoutLibraryStore? = nil) -> WorkoutLibraryStoreActor {
        WorkoutLibraryStoreActor(store: store ?? makeStore())
    }

    private func makeAppState(
        store: FileWorkoutLibraryStore? = nil,
        loadSampleWorkout: Bool = true
    ) -> AppState {
        let storeActor = store.map { WorkoutLibraryStoreActor(store: $0) }
        let importService = WorkoutImportService()
        let state = AppState(storeActor: storeActor, importService: importService, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        if loadSampleWorkout {
            // For tests that need synchronous startup, call start() and wait.
            // But many tests set up state directly, so we handle that below.
        }
        return state
    }

    private func makeWorkout(
        id: UUID = UUID(),
        name: String = "Test Run",
        distance: Double = 5000,
        duration: Double = 1800
    ) -> RunWorkout {
        var points: [RoutePoint] = []
        for i in 0...10 {
            let point = RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 100),
                latitude: 37.0 + Double(i) * 0.0001,
                longitude: -122.0 + Double(i) * 0.0001,
                altitudeMeters: 100 + Double(i),
                distanceFromStartMeters: distance / 10 * Double(i),
                elapsedSeconds: duration / 10 * Double(i)
            )
            points.append(point)
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(
                totalDistanceMeters: distance,
                totalElapsedSeconds: duration
            )
        )
    }

    private func writeImportFile(for workout: RunWorkout) throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = tempDir.appendingPathComponent("import.json")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try encoder.encode(workout).write(to: url, options: .atomic)
        return url
    }

    // MARK: - Startup With No Saved Workouts Loads Demos

    @Test func testStartupWithNoSavedWorkoutsLoadsDemos() async {
        let store = makeStore()
        let appState = makeAppState(store: store)

        await appState.start()

        // With no manifest, it should load bundled demos.
        #expect(appState.workouts.count >= 1)
        #expect(appState.selectedWorkout != nil)
        #expect(appState.operationState == .idle)
    }

    @Test func testStartupWithEmptyManifestLoadsDemos() async throws {
        let store = makeStore()
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: []))

        let appState = makeAppState(store: store)
        await appState.start()

        #expect(appState.workouts.count >= 1)
    }

    @Test func testDeletingTagKeepsActiveCollectionUnmodifiedAfterSavedFilterRepair() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "Tagged Run")
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [tag.id], match: .any)
                )
            )
        )
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id,
            tags: [tag],
            tagAssignments: [WorkoutTagAssignment(workoutID: workout.id, tagIDs: [tag.id])],
            smartCollections: [collection]
        ))

        let appState = makeAppState(store: store)
        await appState.start()
        appState.navigation.showSmartCollection(id: collection.id)
        #expect(!appState.workoutLibrary.isCollectionModified)

        let deleted = await appState.libraryOrganization.deleteTag(id: tag.id)
        #expect(deleted)
        #expect(!appState.workoutLibrary.isCollectionModified)
        #expect(appState.workoutLibrary.tagFilter == .anyTags)
    }

    // MARK: - Startup With Saved Workouts Does Not Insert Demos

    @Test func testStartupWithSavedWorkoutsDoesNotInsertDemos() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "My Persisted Run")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))

        let appState = makeAppState(store: store)

        // Before start(), nothing is loaded: no demos flash during startup.
        #expect(appState.workouts.isEmpty)
        #expect(appState.selectedWorkout == nil)
        #expect(appState.operationState == .idle)

        await appState.start()

        #expect(appState.workouts.count == 1)
        #expect(appState.workouts.first?.metadata.name == "My Persisted Run")
        #expect(appState.selectedWorkout?.id == workout.id)
        // The restored selection is loaded into the replay controller.
        #expect(abs(appState.replayController.state.totalDistance - (workout.routePoints.last?.distanceFromStartMeters ?? 0)) <= 0.001)
    }

    @Test func testStartupRepairsStaleSelectedWorkoutID() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "Valid")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: UUID()
        ))

        let appState = makeAppState(store: store)
        await appState.start()

        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(try store.loadManifest().selectedWorkoutID == workout.id)
    }

    // MARK: - Successful Import Persists

    @Test func testSuccessfulImportPersists() async throws {
        let store = makeStore()
        let appState = makeAppState(store: store, loadSampleWorkout: false)
        let url = try writeImportFile(for: makeWorkout(name: "Imported Run"))

        await appState.imports.importWorkout(from: url)

        let importedID = try #require(appState.selectedWorkout?.id)
        #expect(appState.operationState == .idle)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.metadata.name == "Imported Run")
        #expect(store.workoutExists(id: importedID))
        #expect(try store.loadManifest().workoutIDs == [importedID])

        // Verify persistence across restarts.
        let freshAppState = makeAppState(store: store)
        await freshAppState.start()
        #expect(freshAppState.workouts.map(\.id) == [importedID])
        #expect(freshAppState.selectedWorkout?.id == importedID)
    }

    // MARK: - Failed Persistence Does Not Leave False In-Memory Success

    @Test func testFailedPersistenceDoesNotAddToMemory() async throws {
        let seed = makeWorkout(name: "Existing")
        let store = ManifestSaveFailingStore(workout: seed)
        let storeActor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        let importService = WorkoutImportService()
        let appState = AppState(storeActor: storeActor, importService: importService, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let url = try writeImportFile(for: makeWorkout(name: "Cannot Persist"))

        await appState.imports.importWorkout(from: url)

        #expect(appState.workouts.isEmpty)
        #expect(appState.selectedWorkout == nil)
        #expect(appState.showingError)
        #expect(appState.operationState == .idle)
        #expect(
            appState.errorMessage?.contains("could not be saved") == true
            || appState.errorMessage?.contains("Write failed") == true
        )
    }

    // MARK: - Delete Updates Persistence And Selection

    @Test func testDeleteUpdatesPersistenceAndSelection() async throws {
        let store = makeStore()
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        try store.saveWorkout(w1)
        try store.saveWorkout(w2)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [w1.id, w2.id],
            selectedWorkoutID: w1.id
        ))

        let appState = makeAppState(store: store)
        await appState.start()
        #expect(appState.workouts.count == 2)

        await appState.deleteWorkout(id: w1.id)

        #expect(appState.operationState == .idle)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.id == w2.id)

        // Verify persistence
        let freshAppState = makeAppState(store: store)
        await freshAppState.start()
        #expect(freshAppState.workouts.count == 1)
        #expect(freshAppState.workouts.first?.id == w2.id)
        #expect(freshAppState.selectedWorkout?.id == w2.id)
    }

    @Test func testDeleteManifestFailureLeavesPublishedStateUnchanged() async {
        let workout = makeWorkout(name: "Cannot Delete")
        let store = ManifestSaveFailingStore(workout: workout)
        let storeActor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        let appState = AppState(storeActor: storeActor, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])
        appState.selectedWorkout = workout

        await appState.deleteWorkout(id: workout.id)

        #expect(appState.workouts.map(\.id) == [workout.id])
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("Could not delete workout") == true)
    }

    @Test func testDeleteBundledDemoDoesNotRequirePersistedManifest() async {
        let store = makeStore()
        let appState = makeAppState(store: store)
        await appState.start()
        let demo = appState.workouts[0]
        let initialCount = appState.workouts.count

        await appState.deleteWorkout(id: demo.id)

        #expect(appState.workouts.count == initialCount - 1)
        #expect(!appState.showingError)
    }

    @Test func testDeleteFileFailureOrphansFileAndWarns() async throws {
        let workout = makeWorkout(name: "Orphaned")
        let store = WorkoutDeleteFailingStore(workout: workout)
        let storeActor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        let appState = AppState(storeActor: storeActor, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])
        appState.selectedWorkout = workout

        await appState.deleteWorkout(id: workout.id)

        // Manifest committed, file orphaned. Workout removed from UI with warning.
        // It was the last workout, so nothing stays selected.
        #expect(appState.workouts.isEmpty)
        #expect(appState.selectedWorkout == nil)
        #expect(appState.showingError)
        #expect(appState.operationState == .idle)
    }

    // MARK: - Deleting Comparison Workout Clears Comparison State

    @Test func testDeleteComparisonWorkoutClearsComparison() async throws {
        let store = makeStore()
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        try store.saveWorkout(primary)
        try store.saveWorkout(comparison)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [primary.id, comparison.id],
            selectedWorkoutID: primary.id
        ))

        let appState = makeAppState(store: store)
        await appState.start()
        appState.comparisonViewModel.setComparison(comparison)
        #expect(appState.workspaceMode == .comparison)

        await appState.deleteWorkout(id: comparison.id)

        #expect(appState.workspaceMode != .comparison)
        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
    }

    // MARK: - Selection Persists Across App Restarts

    @Test func testSelectionPersistsAcrossRestarts() async throws {
        let store = makeStore()
        let w1 = makeWorkout(name: "First")
        let w2 = makeWorkout(name: "Second")
        try store.saveWorkout(w1)
        try store.saveWorkout(w2)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [w1.id, w2.id],
            selectedWorkoutID: w1.id
        ))

        // First launch
        let appState1 = makeAppState(store: store)
        await appState1.start()
        #expect(appState1.selectedWorkout?.id == w1.id)

        // User selects second workout
        appState1.selectWorkout(w2)
        #expect(appState1.selectedWorkout?.id == w2.id)

        // Give async selection persistence time to complete.
        try await Task.sleep(nanoseconds: 500_000_000)

        // Second launch — should restore w2
        let appState2 = makeAppState(store: store)
        await appState2.start()
        #expect(appState2.selectedWorkout?.id == w2.id)
    }

    @Test func testSelectionPersistenceFailureIsReported() async {
        let workout = makeWorkout(name: "Selection")
        let store = ManifestSaveFailingStore(workout: workout)
        let storeActor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        let appState = AppState(storeActor: storeActor, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])

        appState.selectWorkout(workout)

        #expect(appState.selectedWorkout?.id == workout.id)
        // Wait for async persistence to fail.
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("could not be saved") == true)
    }

    @Test func testClearingSelectionPersistsNilSelection() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "Selection")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))
        let appState = makeAppState(store: store)
        await appState.start()

        appState.selectWorkout(nil)

        #expect(appState.selectedWorkout == nil)
        // Wait for async persistence.
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(try store.loadManifest().selectedWorkoutID == nil)
    }

    // MARK: - Corrupt Manifest Falls Back To Demos

    @Test func testCorruptManifestFallsBackToDemos() async throws {
        let store = makeStore()
        try store.ensureDirectoriesExist()
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try "{bad json".data(using: .utf8)!.write(to: manifestURL)

        let appState = makeAppState(store: store)
        await appState.start()

        // Should fall back to demos.
        #expect(appState.workouts.count >= 1)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("Failed to load library") == true)
    }

    // MARK: - Corrupt Workout File Skips It

    @Test func testCorruptWorkoutFileSkippedWithWarning() async throws {
        let store = makeStore()
        let validWorkout = makeWorkout(name: "Valid")
        let corruptID = UUID()

        try store.saveWorkout(validWorkout)
        try store.ensureDirectoriesExist()
        // Write corrupt file
        let corruptURL = tempDir
            .appendingPathComponent("workouts")
            .appendingPathComponent("\(corruptID.uuidString).json")
        try "not valid json".data(using: .utf8)!.write(to: corruptURL)

        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [corruptID, validWorkout.id],
            selectedWorkoutID: corruptID
        ))

        let appState = makeAppState(store: store)
        await appState.start()

        // Valid workout should still load.
        #expect(appState.workouts.count == 1)
        #expect(appState.workouts.first?.metadata.name == "Valid")

        // Should have reported an error about the corrupt workout.
        #expect(appState.showingError)
        #expect(appState.errorMessage != nil)
        #expect(appState.errorMessage!.contains("corrupted") || appState.errorMessage!.contains("skipped"))
    }

    // MARK: - Missing All Workout Files Falls Back To Demos

    @Test func testMissingAllWorkoutFilesFallsBackToDemos() async throws {
        let store = makeStore()
        let missingID = UUID()
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [missingID],
            selectedWorkoutID: missingID
        ))

        let appState = makeAppState(store: store)
        await appState.start()

        // Should fall back to demos since all workouts are missing.
        #expect(appState.workouts.count >= 1)
    }

    // MARK: - No Store (Legacy Test Behavior)

    @Test func testNoStoreLoadsDemos() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()
        // With nil store, should load demos via loadSampleWorkouts.
        #expect(appState.workouts.count >= 1)
    }
}

// MARK: - Test Fakes

private nonisolated final class ManifestSaveFailingStore: WorkoutLibraryStoring, Sendable {
    private struct State {
        var didDeleteWorkoutFile = false
        var savedWorkoutID: UUID?
        var deletedWorkoutIDs: [UUID] = []
    }

    private let workout: RunWorkout
    private let manifest: WorkoutLibraryManifest
    private let state = Mutex(State())

    init(workout: RunWorkout) {
        self.workout = workout
        self.manifest = WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        )
    }

    func loadManifest() throws -> WorkoutLibraryManifest {
        manifest
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        throw WorkoutLibraryError.writeFailed("simulated manifest failure")
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        workout
    }

    func saveWorkout(_ workout: RunWorkout) throws {
        state.withLock { $0.savedWorkoutID = workout.id }
    }

    func deleteWorkout(id: UUID) throws {
        state.withLock { state in
            state.didDeleteWorkoutFile = true
            state.deletedWorkoutIDs.append(id)
        }
    }

    func workoutExists(id: UUID) -> Bool {
        id == workout.id
    }
}

private nonisolated final class WorkoutDeleteFailingStore: WorkoutLibraryStoring, Sendable {
    private let workout: RunWorkout
    private let manifest: Mutex<WorkoutLibraryManifest>

    init(workout: RunWorkout) {
        self.workout = workout
        self.manifest = Mutex(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))
    }

    func loadManifest() throws -> WorkoutLibraryManifest {
        manifest.withLock { $0 }
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        self.manifest.withLock { $0 = manifest }
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        workout
    }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {
        throw WorkoutLibraryError.writeFailed("simulated file deletion failure")
    }

    func workoutExists(id: UUID) -> Bool {
        id == workout.id
    }
}
