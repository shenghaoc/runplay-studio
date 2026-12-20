import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The scene-storage selected-workout handoff: a valid ID restores that
/// workout, a stale or malformed ID falls back to no selection, and an absent
/// ID leaves the library's normal startup choice alone.
@MainActor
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
        let store = FileWorkoutLibraryStore(rootURL: root)
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        return appState
    }

    @Test func testValidStoredIDSelectsThatWorkout() async throws {
        let first = makeWorkout("First")
        let second = makeWorkout("Second")
        let appState = try await startedAppState([first, second])

        let restored = await appState.restoreSelectedWorkoutFromStorage(second.id.uuidString)

        #expect(restored)
        #expect(appState.selectedWorkout?.id == second.id)
    }

    @Test func testStaleStoredIDFallsBackToNil() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        let restored = await appState.restoreSelectedWorkoutFromStorage(UUID().uuidString)

        #expect(!restored)
        #expect(appState.selectedWorkout == nil)
    }

    @Test func testMalformedStoredIDFallsBackToNil() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        let restored = await appState.restoreSelectedWorkoutFromStorage("not-a-uuid")

        #expect(!restored)
        #expect(appState.selectedWorkout == nil)
    }

    @Test func testAbsentStoredIDKeepsStartupSelection() async throws {
        let first = makeWorkout("First")
        let appState = try await startedAppState([first])

        let restored = await appState.restoreSelectedWorkoutFromStorage("")

        #expect(restored)
        #expect(appState.selectedWorkout?.id == first.id)
    }
}
