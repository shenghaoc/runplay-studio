import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@MainActor
@Suite struct WorkoutLibraryNavigationTests {

    private func makeWorkout(name: String, start: Date? = Date(timeIntervalSince1970: 1_700_000_000)) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: [
                RoutePoint(
                    timestamp: start ?? Date(timeIntervalSince1970: 1_700_000_000),
                    latitude: 1.3,
                    longitude: 103.8,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: (start ?? Date(timeIntervalSince1970: 1_700_000_000)).addingTimeInterval(100),
                    latitude: 1.31,
                    longitude: 103.9,
                    distanceFromStartMeters: 1_000,
                    elapsedSeconds: 100
                )
            ],
            summary: RunSummary(totalDistanceMeters: 1_000, totalElapsedSeconds: 100)
        )
    }

    @Test func testSelectingWorkoutFromAllRunsOpensWorkoutWorkspace() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showWorkoutLibrary()

        appState.navigation.openWorkoutFromLibrary(WorkoutSummary(b))

        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == b.id)
    }

    @Test func testEnteringComparisonExitsAllRuns() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showWorkoutLibrary()

        appState.comparisonViewModel.setComparison(b)

        #expect(appState.workspaceMode == .comparison)
        #expect(appState.workspaceMode != .workoutLibrary)
    }

    @Test func testDeletionWhileAllRunsVisibleKeepsAllRuns() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showWorkoutLibrary()

        await appState.deleteWorkout(id: a.id)

        #expect(appState.workspaceMode == .workoutLibrary)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.id == b.id)
    }

    @Test func testApplySidebarSelectionAllRuns() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)

        appState.navigation.applySidebarSelection(.allRuns)

        #expect(appState.workspaceMode == .workoutLibrary)
        #expect(appState.selectedWorkout?.id == a.id)
        #expect(appState.navigation.sidebarSelection == .allRuns)
    }

    @Test func testWorkspaceMenuCommandOpensAllRuns() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)

        appState.navigation.handleWorkspaceCommand(.showAllRuns)

        #expect(appState.workspaceMode == .workoutLibrary)
        #expect(appState.selectedWorkout?.id == a.id)
    }

    @Test func testDemoFavoriteDisabledWithoutPersistedLibrary() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "Demo")
        appState.showLibrary([a])
        #expect(!appState.libraryOrganization.canFavorite(a))
        #expect(!appState.libraryOrganization.canEditLibraryMetadata(a))
        let ok = await appState.libraryOrganization.setFavorite(true, workoutID: a.id)
        #expect(!ok)
        #expect(appState.libraryOrganization.favoriteWorkoutIDs.isEmpty)
    }



    @Test func testAllRunsFiltersDoNotAffectHeatmapInputs() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.workoutLibrary.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [])
        appState.workoutLibrary.searchText = "A"
        appState.workoutLibrary.favoriteFilter = .favoritesOnly

        appState.navigation.showPersonalHeatmap()

        #expect(appState.workspaceMode == .personalHeatmap)
        for _ in 0..<500 {
            if appState.personalHeatmap.snapshot != nil { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        // Heatmap still receives full library, not All Runs filter subset: the
        // filter above matches no run, and the builder reports its input count.
        #expect(appState.personalHeatmap.snapshot?.diagnostics.totalCandidateWorkouts == 2)
    }
}

@MainActor
@Suite final class WorkoutLibraryPersistenceIntegrationTests {
    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryPersist-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeImportableWorkout(name: String) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_700_000_000)),
            source: .json,
            routePoints: [
                RoutePoint(
                    timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                    latitude: 1.3,
                    longitude: 103.8,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: Date(timeIntervalSince1970: 1_700_000_100),
                    latitude: 1.31,
                    longitude: 103.9,
                    distanceFromStartMeters: 1_000,
                    elapsedSeconds: 100
                )
            ],
            summary: RunSummary(totalDistanceMeters: 1_000, totalElapsedSeconds: 100)
        )
    }

    @Test func testFirstImportReplacesDemosAndEnablesFavoriteOnlyForLibraryID() async throws {
        let store = FileWorkoutLibraryStore(rootURL: tempDir)
        let actor = WorkoutLibraryStoreActor(store: store)
        let appState = AppState(storeActor: actor, importService: WorkoutImportService(), accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()

        // Empty store → demos.
        #expect(!appState.hasPersistedLibrary)
        #expect(appState.libraryWorkoutIDs.isEmpty)
        let demoIDs = Set(appState.workouts.map(\.id))
        #expect(!demoIDs.isEmpty)
        for demo in appState.workouts {
            #expect(!appState.libraryOrganization.canFavorite(demo))
            #expect(!appState.libraryOrganization.canEditLibraryMetadata(demo))
        }

        let toImport = makeImportableWorkout(name: "Imported")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("import.json")
        try encoder.encode(toImport).write(to: url)

        await appState.imports.importWorkout(from: url)

        #expect(appState.hasPersistedLibrary)
        #expect(appState.workouts.count == 1)
        #expect(appState.libraryWorkoutIDs.count == 1)
        #expect(demoIDs.isDisjoint(with: appState.libraryWorkoutIDs))
        let imported = try #require(appState.workouts.first)
        #expect(appState.libraryOrganization.canFavorite(imported))
        #expect(appState.libraryOrganization.canEditLibraryMetadata(imported))

        let favOK = await appState.libraryOrganization.setFavorite(true, workoutID: imported.id)
        #expect(favOK)
        #expect(appState.libraryOrganization.favoriteWorkoutIDs.contains(imported.id))
    }
}
