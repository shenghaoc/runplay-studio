import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@MainActor
@Suite final class AppStateAsyncTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateAsyncTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeStore() -> FileWorkoutLibraryStore {
        FileWorkoutLibraryStore(rootURL: tempDir)
    }

    private func makeWorkout(
        id: UUID = UUID(),
        name: String = "Test Run",
        pointCount: Int = 11
    ) -> RunWorkout {
        var points: [RoutePoint] = []
        for i in 0..<pointCount {
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 100),
                latitude: 37.0 + Double(i) * 0.0001,
                longitude: -122.0 + Double(i) * 0.0001,
                altitudeMeters: 100 + Double(i),
                distanceFromStartMeters: 500 * Double(i),
                elapsedSeconds: 180 * Double(i)
            ))
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 5000, totalElapsedSeconds: 1800)
        )
    }

    private func writeImportFile(for workout: RunWorkout) throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = tempDir.appendingPathComponent("\(workout.id).json")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try encoder.encode(workout).write(to: url, options: .atomic)
        return url
    }

    // MARK: - Import Operation State

    @Test func testReimportingSameWorkoutDoesNotDuplicateUIEntry() async throws {
        let store = makeStore()
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout(name: "Imported Once")
        let appState = AppState(
            storeActor: storeActor,
            importService: FixedWorkoutImportService(workout: workout),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        let url = tempDir.appendingPathComponent("same-workout.json")

        await appState.imports.importWorkout(from: url)
        await appState.imports.importWorkout(from: url)

        #expect(appState.workouts.map(\.id) == [workout.id])
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(try store.loadManifest().workoutIDs == [workout.id])
    }

    @Test func testMissingFileImportDoesNotAddToUI() async throws {
        let store = makeStore()
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let appState = AppState(storeActor: storeActor, importService: WorkoutImportService(), accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        // Try to import a nonexistent file.
        let url = tempDir.appendingPathComponent("nonexistent.json")
        await appState.imports.importWorkout(from: url)

        #expect(appState.workouts.isEmpty)
        #expect(appState.showingError)
        #expect(appState.operationState == .idle)
    }

    @Test func testParseFailureDoesNotAddToUI() async throws {
        let store = makeStore()
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let appState = AppState(storeActor: storeActor, importService: WorkoutImportService(), accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        // Import a file that exists and does not parse.
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("broken.json")
        try Data("{not json".utf8).write(to: url)
        await appState.imports.importWorkout(from: url)

        #expect(appState.workouts.isEmpty)
        #expect(appState.showingError)
        // Every parse-level message names the file; the missing-file message
        // does not.
        #expect(appState.errorMessage?.contains("broken.json") == true)
        #expect(appState.operationState == .idle)
    }

    // MARK: - Cancellation

    @Test func testCancelledImportDoesNotAddToUI() async throws {
        let store = makeStore()
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout(name: "Cancelled Import")
        let url = try writeImportFile(for: workout)

        // Use a slow import service that we can cancel before it completes.
        let slowService = SlowImportService(delaySeconds: 5.0)
        let appState = AppState(storeActor: storeActor, importService: slowService, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        let task = Task { await appState.imports.importWorkout(from: url) }

        // Give the task time to start and set operationState.
        try await Task.sleep(nanoseconds: 50_000_000)

        // Cancel before the slow import completes.
        task.cancel()

        // Wait for the task to finish.
        _ = await task.value

        // The workout should NOT have been added.
        #expect(appState.workouts.isEmpty)
        #expect(appState.operationState == .idle)
    }

    @Test func testRapidReselectionPersistsTheLastSelectionWithoutError() async throws {
        let store = makeStore()
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        try store.saveWorkout(w1)
        try store.saveWorkout(w2)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [w1.id, w2.id],
            selectedWorkoutID: w1.id
        ))

        let appState = AppState(storeActor: storeActor, importService: WorkoutImportService(), accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()

        // Rapidly select w1 then w2. The second call cancels the first
        // selection task, but the store write does not check cancellation, so
        // the first write still completes.
        appState.selectWorkout(w1)
        appState.selectWorkout(w2)

        // Wait for persistence.
        try await Task.sleep(nanoseconds: 500_000_000)

        // Neither write shows an error, and the last selection wins.
        #expect(!appState.showingError)
        #expect(appState.selectedWorkout?.id == w2.id)

        // Manifest should reflect w2.
        let manifest = try store.loadManifest()
        #expect(manifest.selectedWorkoutID == w2.id)
    }
}

// MARK: - Test Fakes

/// Import service that delays for a controllable duration, allowing cancellation testing.
private actor SlowImportService: WorkoutImportServicing {
    private let delaySeconds: Double

    init(delaySeconds: Double) {
        self.delaySeconds = delaySeconds
    }

    func importWorkout(from url: URL) async throws -> RunWorkout {
        try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
        try Task.checkCancellation()
        return try WorkoutImporterFactory.importWorkout(from: url)
    }

    func importWorkout(from input: WorkoutImportInput) async throws -> RunWorkout {
        try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
        try Task.checkCancellation()
        return try WorkoutImporterFactory.importWorkout(from: input)
    }
}

private actor FixedWorkoutImportService: WorkoutImportServicing {
    private let workout: RunWorkout

    init(workout: RunWorkout) {
        self.workout = workout
    }

    func importWorkout(from url: URL) async throws -> RunWorkout {
        workout
    }

    func importWorkout(from input: WorkoutImportInput) async throws -> RunWorkout {
        workout
    }
}
