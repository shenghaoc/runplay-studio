import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// A stored default tag can predate normalisation (#183), so the import path
/// normalises it where it is applied.
@MainActor
@Suite final class WatchFolderImportTagTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("WatchFolderImportTag-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @Test func testAnUnnormalisedStoredTagIsTrimmedWhenImportsApplyIt() async throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: library)),
            importService: WorkoutImportService(),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )

        let result = await appState.imports.performWatchFolderImport(
            from: try writeGPX(),
            configuration: WatchFolderConfiguration(
                displayName: "Inbox", bookmarkData: Data(), defaultTagName: "\t Garmin \n"
            )
        )

        #expect(result.outcome == .imported)
        #expect(appState.libraryOrganization.tags.map(\.name) == ["Garmin"])
    }

    @Test func testABlankStoredTagAppliesNoTag() async throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: library)),
            importService: WorkoutImportService(),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )

        let result = await appState.imports.performWatchFolderImport(
            from: try writeGPX(),
            configuration: WatchFolderConfiguration(
                displayName: "Inbox", bookmarkData: Data(), defaultTagName: "  \t "
            )
        )

        #expect(result.outcome == .imported)
        #expect(appState.libraryOrganization.tags.isEmpty)
    }

    // MARK: - Cancellation

    /// A single-file import whose task is cancelled ends quietly: no alert,
    /// nothing in the library, and the app is idle again.
    @Test func testCancelledSingleFileImportShowsNoErrorAndImportsNothing() async throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: library)),
            importService: WorkoutImportService(),
            accessibilityAnnouncer: announcer
        )
        let url = try writeGPX()

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await appState.imports.importWorkout(from: url)
        }
        await task.value

        #expect(!appState.showingError)
        #expect(appState.workouts.isEmpty)
        #expect(appState.operationState == .idle)
        #expect(throws: (any Error).self) { try FileWorkoutLibraryStore(rootURL: library).loadManifest() }

        // The same file imports in a task that is not cancelled.
        await appState.imports.importWorkout(from: url)
        #expect(appState.workouts.count == 1)
    }

    /// A watch-folder import whose task is cancelled reports a cancel, not a
    /// failed file.
    @Test func testCancelledWatchFolderImportIsNotAFailure() async throws {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: library)),
            importService: WorkoutImportService(),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        let url = try writeGPX()

        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await appState.imports.performWatchFolderImport(
                from: url,
                configuration: WatchFolderConfiguration(displayName: "Inbox", bookmarkData: Data(), defaultTagName: "")
            )
        }
        let result = await task.value

        #expect(result.wasCancelled)
        #expect(!appState.showingError)
        #expect(appState.workouts.isEmpty)
    }

    private func writeGPX() throws -> URL {
        var points = ""
        for index in 0..<30 {
            let latitude = 46.4400 + Double(index) * 0.0002
            let time = Date(timeIntervalSince1970: 1_767_225_600 + Double(index) * 8)
            points += "<trkpt lat=\"\(latitude)\" lon=\"7.3000\"><ele>100</ele><time>\(ISO8601DateFormatter().string(from: time))</time></trkpt>\n"
        }
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><name>Run</name><trkseg>
        \(points)</trkseg></trk></gpx>
        """
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("run.gpx")
        try Data(gpx.utf8).write(to: url)
        return url
    }
}
