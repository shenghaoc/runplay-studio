import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// What the app does with the alert about a library that cannot be loaded.
@Suite final class LibraryStartFreshAppTests {
    private let root: URL
    private let library: URL
    private let storeFile: URL
    private let garbage = Data(repeating: 0x5A, count: 8_192)

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryStartFreshAppTests-\(UUID())")
        library = root.appendingPathComponent("library")
        storeFile = library.appendingPathComponent("Library/Library.store")
        try FileManager.default.createDirectory(
            at: storeFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try garbage.write(to: storeFile)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func startedAppState() async -> AppState {
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: library)),
            importService: WorkoutImportService(),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        return appState
    }

    @Test func testClosingTheAlertChangesNothing() async throws {
        let appState = await startedAppState()
        let folder = try #require(appState.errors.first?.oldLibraryFolder)
        #expect(appState.errorMessage?.contains(folder.path) == true)

        appState.closeErrorAlert()

        #expect(appState.libraryLoadFailed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.path) == ["Library"])
        #expect(try Data(contentsOf: storeFile) == garbage)
        // The next launch asks again.
        #expect(await startedAppState().errors.first?.oldLibraryFolder == folder)
    }

    @Test func testStartingFreshShowsTheDemosAndAnImportIsSaved() async throws {
        let appState = await startedAppState()
        let remembered = UUID()
        await appState.restoreSelectedWorkoutFromStorage(remembered.uuidString)
        #expect(appState.workoutIDToRemember == remembered)
        let folder = try #require(appState.errors.first?.oldLibraryFolder)
        appState.closeErrorAlert()

        await appState.startFreshLibrary(movingOldLibraryTo: folder)

        #expect(appState.errors.isEmpty)
        #expect(!appState.libraryLoadFailed)
        #expect(appState.operationState == .idle)
        #expect(appState.workoutIDToRemember != remembered)
        #expect(!appState.workouts.isEmpty)
        #expect(try Data(contentsOf: folder.appendingPathComponent("Library.store")) == garbage)

        let file = root.appendingPathComponent("run.json")
        try Data(
            #"{"routePoints":[{"timestamp":"2026-01-01T00:00:00Z","latitude":1.3,"longitude":103.8},{"timestamp":"2026-01-01T00:00:10Z","latitude":1.3003,"longitude":103.8}]}"#.utf8
        ).write(to: file)
        await appState.imports.importWorkout(from: file)

        #expect(appState.errors.isEmpty)
        // Spotlight follows this library from the first import on.
        #expect(appState.indexableLibrary?.libraryWorkoutIDs.count == 1)
        let relaunched = await startedAppState()
        #expect(relaunched.errors.isEmpty)
        #expect(relaunched.libraryWorkoutIDs == appState.libraryWorkoutIDs)
    }

    @Test func testAFailedMoveIsReportedAndKeepsTheOldLibrary() async throws {
        let appState = await startedAppState()
        let folder = try #require(appState.errors.first?.oldLibraryFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        appState.closeErrorAlert()

        await appState.startFreshLibrary(movingOldLibraryTo: folder)

        #expect(appState.showingError)
        #expect(appState.errors.first?.oldLibraryFolder == nil)
        #expect(appState.libraryLoadFailed)
        #expect(appState.operationState == .idle)
        #expect(try Data(contentsOf: storeFile) == garbage)
    }

    /// The library can be read again when the user presses the button.
    @Test func testALibraryThatLoadsAfterAllIsUsedWithTheRememberedRun() async throws {
        let appState = await startedAppState()
        let folder = try #require(appState.errors.first?.oldLibraryFolder)
        let runs = [RunWorkout(source: .gpx), RunWorkout(source: .gpx)]
        await appState.restoreSelectedWorkoutFromStorage(runs[1].id.uuidString)
        try FileManager.default.removeItem(at: storeFile)
        try SwiftDataWorkoutLibraryStore(rootURL: library)
            .save(WorkoutLibraryState(workoutIDs: runs.map(\.id), selectedWorkoutID: runs[0].id), writing: runs)
        appState.closeErrorAlert()

        await appState.startFreshLibrary(movingOldLibraryTo: folder)

        #expect(!appState.libraryLoadFailed)
        #expect(appState.workouts.map(\.id) == runs.map(\.id))
        #expect(appState.selectedWorkout?.id == runs[1].id)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
