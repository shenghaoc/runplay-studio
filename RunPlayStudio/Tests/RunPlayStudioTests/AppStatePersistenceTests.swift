import Foundation
import Testing
@testable import RunPlayCore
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

    private func makeStore() -> SwiftDataWorkoutLibraryStore {
        SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    /// A library with one saved run, whose further saves fail.
    private func makeFailingStoreActor(listing workout: RunWorkout) throws -> WorkoutLibraryStoreActor {
        try makeStore().save(
            WorkoutLibraryState(workoutIDs: [workout.id], selectedWorkoutID: workout.id), writing: [workout]
        )
        return WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir) {
            throw WorkoutLibraryError.writeFailed("simulated")
        })
    }

    private func makeStoreActor(store: SwiftDataWorkoutLibraryStore? = nil) -> WorkoutLibraryStoreActor {
        WorkoutLibraryStoreActor(store: store ?? makeStore())
    }

    private func makeAppState(
        store: SwiftDataWorkoutLibraryStore? = nil,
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

        // With nothing saved, it should load bundled demos.
        #expect(appState.workouts.count >= 1)
        #expect(appState.selectedWorkout != nil)
        #expect(appState.operationState == .idle)
    }

    @Test func testStartupWithEmptyLibraryLoadsDemos() async throws {
        let store = makeStore()
        try store.save(WorkoutLibraryState(workoutIDs: []))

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
        try store.save(WorkoutLibraryState(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id,
            tags: [tag],
            tagAssignments: [WorkoutTagAssignment(workoutID: workout.id, tagIDs: [tag.id])],
            smartCollections: [collection]
        ), writing: [workout])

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
        try store.save(WorkoutLibraryState(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ), writing: [workout])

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

    @Test func testStartupIgnoresAStaleSelectedWorkoutID() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "Valid")
        try store.save(WorkoutLibraryState(
            workoutIDs: [workout.id],
            selectedWorkoutID: UUID()
        ), writing: [workout])

        let appState = makeAppState(store: store)
        await appState.start()

        #expect(appState.selectedWorkout?.id == workout.id)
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
        #expect(try store.loadWorkout(id: importedID).id == importedID)
        #expect(try #require(try store.loadState()).workoutIDs == [importedID])

        // Verify persistence across restarts.
        let freshAppState = makeAppState(store: store)
        await freshAppState.start()
        #expect(freshAppState.workouts.map(\.id) == [importedID])
        #expect(freshAppState.selectedWorkout?.id == importedID)
    }

    // MARK: - Failed Persistence Does Not Leave False In-Memory Success

    @Test func testFailedPersistenceDoesNotAddToMemory() async throws {
        let seed = makeWorkout(name: "Existing")
        let storeActor = try makeFailingStoreActor(listing: seed)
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
        try store.save(WorkoutLibraryState(
            workoutIDs: [w1.id, w2.id],
            selectedWorkoutID: w1.id
        ), writing: [w1, w2])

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

    @Test func testFailedDeleteLeavesPublishedStateUnchanged() async throws {
        let workout = makeWorkout(name: "Cannot Delete")
        let storeActor = try makeFailingStoreActor(listing: workout)
        let appState = AppState(storeActor: storeActor, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])
        appState.selectedWorkout = workout

        await appState.deleteWorkout(id: workout.id)

        #expect(appState.workouts.map(\.id) == [workout.id])
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("Could not delete workout") == true)
    }

    @Test func testDeleteBundledDemoDoesNotRequireAPersistedLibrary() async {
        let store = makeStore()
        let appState = makeAppState(store: store)
        await appState.start()
        let demo = appState.workouts[0]
        let initialCount = appState.workouts.count

        await appState.deleteWorkout(id: demo.id)

        #expect(appState.workouts.count == initialCount - 1)
        #expect(!appState.showingError)
    }

    // MARK: - Deleting Comparison Workout Clears Comparison State

    @Test func testDeleteComparisonWorkoutClearsComparison() async throws {
        let store = makeStore()
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        try store.save(WorkoutLibraryState(
            workoutIDs: [primary.id, comparison.id],
            selectedWorkoutID: primary.id
        ), writing: [primary, comparison])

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
        try store.save(WorkoutLibraryState(
            workoutIDs: [w1.id, w2.id],
            selectedWorkoutID: w1.id
        ), writing: [w1, w2])

        // First launch
        let appState1 = makeAppState(store: store)
        await appState1.start()
        #expect(appState1.selectedWorkout?.id == w1.id)

        // User selects second workout
        appState1.selectWorkout(w2)
        #expect(appState1.selectedWorkout?.id == w2.id)

        // Await the selection persistence task before relaunching.
        await appState1.selectionTask?.value

        // Second launch — should restore w2
        let appState2 = makeAppState(store: store)
        await appState2.start()
        #expect(appState2.selectedWorkout?.id == w2.id)
    }

    @Test func testSelectionPersistenceFailureIsReported() async throws {
        let workout = makeWorkout(name: "Selection")
        let storeActor = try makeFailingStoreActor(listing: workout)
        let appState = AppState(storeActor: storeActor, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])

        appState.selectWorkout(workout)

        #expect(appState.selectedWorkout?.id == workout.id)
        // Await the selection persistence task to observe its failure.
        await appState.selectionTask?.value
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("could not be saved") == true)
    }

    @Test func testClearingSelectionPersistsNilSelection() async throws {
        let store = makeStore()
        let workout = makeWorkout(name: "Selection")
        try store.save(WorkoutLibraryState(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ), writing: [workout])
        let appState = makeAppState(store: store)
        await appState.start()

        appState.selectWorkout(nil)

        #expect(appState.selectedWorkout == nil)
        await appState.selectionTask?.value
        #expect(try #require(try store.loadState()).selectedWorkoutID == nil)
    }

    // MARK: - Unreadable library falls back to demos

    @Test func testUnreadableLibraryShowsDemosAndIsLeftAlone() async throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("Library.store")
        let garbage = Data(repeating: 0x5A, count: 8_192)
        try garbage.write(to: url)

        let appState = makeAppState(store: makeStore())
        await appState.start()

        #expect(appState.workouts.count >= 1)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("Failed to load library") == true)
        #expect(appState.libraryLoadFailed)
        #expect(try Data(contentsOf: url) == garbage)
    }

    // MARK: - Damaged run

    @Test func testDamagedRunStaysListedAndOpeningItReportsTheError() async throws {
        let store = makeStore()
        let valid = makeWorkout(name: "Valid")
        let damaged = makeWorkout(name: "Damaged")
        try store.save(
            WorkoutLibraryState(workoutIDs: [damaged.id, valid.id], selectedWorkoutID: valid.id),
            writing: [damaged, valid]
        )
        try store.damageData(of: damaged.id)

        let appState = makeAppState(store: store)
        await appState.start()
        #expect(appState.workouts == [WorkoutSummary(damaged), WorkoutSummary(valid)])
        #expect(!appState.showingError)

        await appState.openWorkoutAndWait(id: damaged.id, persistSelection: false)
        #expect(appState.showingError)
        #expect(appState.errorMessage?.contains("corrupted") == true)
        #expect(appState.selectedWorkout?.id == valid.id)
    }

    /// An import that the app did not finish left run data behind.
    @Test func testStartupDeletesWhatAnInterruptedImportLeft() async throws {
        let store = makeStore()
        let workout = makeWorkout()
        try store.save(WorkoutLibraryState(workoutIDs: [workout.id]), writing: [workout])
        let leftover = makeWorkout(name: "Leftover")
        try store.savePayloads([.init(leftover)])
        #expect(try store.hasData(for: leftover.id))

        let appState = makeAppState(store: store)
        await appState.start()

        #expect(appState.workouts == [WorkoutSummary(workout)])
        #expect(try !store.hasData(for: leftover.id))
        #expect(try store.loadWorkout(id: workout.id) == workout)
    }

    // MARK: - No Store (Legacy Test Behavior)

    @Test func testNoStoreLoadsDemos() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()
        // With nil store, should load demos via loadSampleWorkouts.
        #expect(appState.workouts.count >= 1)
    }
}
