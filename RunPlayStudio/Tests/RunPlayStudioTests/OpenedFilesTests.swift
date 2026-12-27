import AppKit
import Foundation
import RunPlayCore
import Observation
import Testing
import UniformTypeIdentifiers
@testable import RunPlayStudio

/// Files that arrive from Finder, the Dock or a drop: one queue that waits
/// for the app instead of losing a file, and one summary at the end.
@Suite final class OpenedFilesTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("OpenedFilesTests-\(UUID().uuidString)")
    private let announcer = RecordingAccessibilityAnnouncer()

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeAppState(importService: any WorkoutImportServicing = WorkoutImportService()) -> AppState {
        AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: folder.appendingPathComponent("library"))
            ),
            importService: importService,
            archiveService: StravaArchiveService(),
            fitSessionService: FITSessionImportService(digest: CryptoKitContentDigest()),
            appleHealthArchiveService: AppleHealthArchiveService(),
            accessibilityAnnouncer: announcer
        )
    }

    private func makeStartedAppState() async -> AppState {
        let appState = makeAppState()
        await appState.start()
        announcer.reset()
        return appState
    }

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func gpx(_ index: Int) -> Data {
        let latitude = 37 + Double(index) / 100
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><name>Run \(index)</name><trkseg>
          <trkpt lat="\(latitude)" lon="-122.42"><time>2024-01-01T08:00:00Z</time></trkpt>
          <trkpt lat="\(latitude + 0.001)" lon="-122.42"><time>2024-01-01T08:00:30Z</time></trkpt>
          <trkpt lat="\(latitude + 0.002)" lon="-122.42"><time>2024-01-01T08:01:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8)
    }

    private func stravaZip() -> Data {
        StoredZip.build([
            (path: "activities.csv", data: Data("""
            Activity ID,Activity Date,Activity Name,Activity Type,Filename
            1,"Jan 1, 2024, 8:00:00 AM",Morning,Run,activities/1.gpx
            """.utf8)),
            (path: "activities/1.gpx", data: gpx(1)),
        ])
    }

    private func healthZip() -> Data {
        StoredZip.build([
            (path: "apple_health_export/export.xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <HealthData locale="en_US">
             <Workout workoutActivityType="HKWorkoutActivityTypeRunning" duration="30" durationUnit="min" sourceName="Watch" startDate="2024-01-01 08:00:00 +0000" endDate="2024-01-01 08:30:00 +0000"/>
            </HealthData>
            """.utf8)),
        ])
    }

    // MARK: - Queue

    @Test func testFilesAreImportedInTheOrderTheyWereOpened() async throws {
        let appState = await makeStartedAppState()
        let urls = try (1...4).map { try write(gpx($0), named: "\($0).gpx") }

        // As the system delivers one Open: the first file alone, then the rest.
        appState.imports.openFiles([urls[0]])
        appState.imports.openFiles(Array(urls[1...]))
        await appState.imports.openedFilesTask?.value

        #expect(appState.workouts.map(\.displayName) == ["1", "2", "3", "4"])
        #expect(appState.selectedWorkout?.displayName == "4")
        #expect(appState.errorMessage == "Imported 4 files.")
        #expect(announcer.messages.filter { $0.hasPrefix("Imported") } == ["Imported 4 files."])
        #expect(appState.imports.openedFilesTask == nil)
    }

    @Test func testAFileOpenedBeforeTheLibraryLoadsWaitsForIt() async throws {
        let first = makeAppState()
        await first.start()
        await first.imports.importWorkout(from: try write(gpx(1), named: "stored.gpx"))

        let appState = makeAppState()
        appState.imports.openFiles([try write(gpx(2), named: "opened.gpx")])
        let importTask = try #require(appState.imports.openedFilesTask)
        await Task.yield()
        #expect(appState.workouts.isEmpty, "nothing is imported before the library has loaded")

        await appState.start()
        await importTask.value

        #expect(appState.workouts.map(\.displayName) == ["stored", "opened"])
        #expect(appState.selectedWorkout?.displayName == "opened")
        #expect(!appState.showingError)
        #expect(announcer.messages.last == "Imported opened.gpx.")
    }

    /// What `importWorkout(from:)` refuses, the queue waits out.
    @Test func testAFileOpenedDuringAReviewIsImportedAfterIt() async throws {
        let appState = await makeStartedAppState()
        await appState.imports.importWorkout(
            from: try write(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        )
        #expect(appState.imports.batchSession != nil)

        appState.imports.openFiles([try write(gpx(1), named: "1.gpx")])
        let importTask = try #require(appState.imports.openedFilesTask)
        await Task.yield()
        #expect(appState.libraryWorkoutIDs.isEmpty)

        appState.imports.cancelBatchImport()
        await importTask.value
        #expect(appState.workouts.map(\.displayName) == ["1"])
    }

    @Test func testFilesWaitForSheetsAlertsAndOperations() async throws {
        let appState = await makeStartedAppState()
        #expect(appState.canImportOpenedFile)

        appState.presentError("Something else")
        #expect(!appState.canImportOpenedFile)
        appState.closeErrorAlert()

        appState.isViewPresentationActive = true
        #expect(!appState.canImportOpenedFile)
        appState.isViewPresentationActive = false

        appState.showDEMFolderImporter = true
        #expect(!appState.canImportOpenedFile)
        appState.showDEMFolderImporter = false

        appState.operationState = .deleting(workoutID: UUID())
        #expect(!appState.canImportOpenedFile)
        appState.operationState = .idle
        #expect(appState.canImportOpenedFile)
    }

    /// The queue can resume in the moment between a file panel closing and the
    /// panel handing over its file.
    @Test func testAFileChosenInAPanelWaitsForAnOpenedFile() async throws {
        let appState = await makeStartedAppState()
        let imports = appState.imports
        imports.openFiles([try write(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")])
        await waitUntil { imports.batchSession != nil }

        let chosen = try write(gpx(1), named: "chosen.gpx")
        let chosenImport = Task { await imports.importWorkout(from: chosen) }
        await Task.yield()
        #expect(appState.libraryWorkoutIDs.isEmpty)

        imports.cancelBatchImport()
        await waitUntil { appState.showingError }
        #expect(appState.errorMessage == "Closed without importing: multi.fit.")
        appState.closeErrorAlert()

        await chosenImport.value
        #expect(appState.workouts.map(\.displayName) == ["chosen"])
    }

    /// The system can hand over files before the app has built its model.
    @Test func testTheDelegateKeepsFilesUntilTheAppTakesThem() {
        let delegate = AppDelegate()
        let urls = ["a.gpx", "b.gpx", "c.gpx"].map { folder.appendingPathComponent($0) }
        var opened: [URL] = []

        delegate.application(.shared, open: Array(urls[..<2]))
        delegate.openFiles = { opened += $0 }
        delegate.application(.shared, open: [urls[2]])

        #expect(opened == urls)
    }

    // MARK: - Archives

    @Test func testArchivesAreRoutedByTheirContents() async throws {
        let appState = await makeStartedAppState()
        // Each archive carries the other's usual name.
        appState.imports.openFiles([
            try write(healthZip(), named: "strava.zip"),
            try write(stravaZip(), named: "apple_health_export.zip"),
            try write(StoredZip.build([(path: "notes.txt", data: Data("x".utf8))]), named: "export.zip"),
        ])
        let imports = appState.imports

        await waitUntil { imports.batchSession != nil }
        let health = try #require(imports.batchSession)
        #expect(health.fileName == "strava.zip")
        guard case .appleHealth = health.source else {
            Issue.record("a Health export under a Strava name is still a Health export")
            return
        }
        imports.cancelBatchImport()

        await waitUntil { imports.batchSession != nil && imports.batchSession !== health }
        let strava = try #require(imports.batchSession)
        #expect(strava.fileName == "apple_health_export.zip")
        guard case .strava = strava.source else {
            Issue.record("a Strava export under a Health name is still a Strava export")
            return
        }
        imports.confirmBatchImport()
        await imports.batchTask?.value
        #expect(strava.report?.importedCount == 1)
        imports.dismissBatchImport()

        await imports.openedFilesTask?.value
        #expect(appState.errorMessage == """
        Imported 1 file.

        Closed without importing: strava.zip.

        export.zip: This ZIP holds neither an Apple Health export nor a Strava bulk export.
        """)
    }

    @Test func testADamagedArchiveIsReportedOnce() async throws {
        let appState = await makeStartedAppState()
        appState.imports.openFiles([try write(Data("not a zip".utf8), named: "broken.zip")])
        await appState.imports.openedFilesTask?.value

        #expect(appState.errorMessage?.hasPrefix("broken.zip: ") == true)
        #expect(announcer.messages == ["Could not import broken.zip."])
        #expect(appState.operationState == .idle)
    }

    // MARK: - Summary

    @Test func testMixedResultsEndInOneSummaryAndOneAnnouncement() async throws {
        let appState = await makeStartedAppState()
        appState.imports.openFiles([
            try write(gpx(1), named: "1.gpx"),
            try write(gpx(1), named: "copy.gpx"),
            try write(Data("text".utf8), named: "notes.txt"),
            try write(Data("<gpx/>".utf8), named: "empty.gpx"),
            try write(gpx(2), named: "2.gpx"),
        ])
        await appState.imports.openedFilesTask?.value

        #expect(appState.workouts.map(\.displayName) == ["1", "2"])
        let message = try #require(appState.errorMessage)
        #expect(message.hasPrefix("""
        Imported 2 files.

        Already in your library: copy.gpx.

        Not a GPX, TCX, FIT, JSON or ZIP file: notes.txt.

        """))
        #expect(message.contains("'empty.gpx'"), "a failure keeps its reason")
        #expect(announcer.messages.filter { !$0.hasSuffix("runs.") && !$0.hasSuffix("run.") } == [
            "Imported 2 files. Already in your library: copy.gpx. "
                + "Not a GPX, TCX, FIT, JSON or ZIP file: notes.txt. Could not import empty.gpx."
        ])
    }

    @Test func testOneFileThatIsAlreadyInTheLibrarySaysSo() async throws {
        let appState = await makeStartedAppState()
        let url = try write(gpx(1), named: "1.gpx")
        appState.imports.openFiles([url])
        await appState.imports.openedFilesTask?.value
        #expect(!appState.showingError)

        appState.imports.openFiles([url])
        await appState.imports.openedFilesTask?.value
        #expect(appState.workouts.count == 1)
        #expect(appState.errorMessage == "Already in your library: 1.gpx.")
    }

    @Test func testOneFileThatWasNotImportedSaysSoOnce() async throws {
        let appState = await makeStartedAppState()
        let imports = appState.imports
        let closed = [
            try write(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit"),
            try write(healthZip(), named: "health.zip"),
            try write(stravaZip(), named: "strava.zip"),
        ]
        for url in closed {
            announcer.reset()
            imports.openFiles([url])
            await waitUntil { imports.isPresentingImportSession && appState.operationState == .idle }
            imports.cancelBatchImport()
            await imports.openedFilesTask?.value

            let message = "Closed without importing: \(url.lastPathComponent)."
            #expect(appState.errorMessage == message)
            #expect(appState.showingError)
            #expect(announcer.messages.filter { $0.hasSuffix(message) || $0.contains("ancel") } == [message])
            appState.closeErrorAlert()
        }
    }

    /// The review's own report is not repeated in an alert.
    @Test func testOneReviewThatShowedItsReportEndsWithoutAnAlert() async throws {
        let appState = await makeStartedAppState()
        let imports = appState.imports
        imports.openFiles([try write(stravaZip(), named: "strava.zip")])
        await waitUntil { imports.batchSession != nil }
        imports.confirmBatchImport()
        await imports.batchTask?.value
        imports.dismissBatchImport()
        await imports.openedFilesTask?.value

        #expect(appState.workouts.count == 1)
        #expect(!appState.showingError)
    }

    // MARK: - Declared types

    /// Finder offers the app for each supported type, never as its default.
    @Test func testTheAppIsAnAlternateViewerOfEverySupportedType() throws {
        let documents = try #require(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]]
        )
        let imported = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UTImportedTypeDeclarations") as? [[String: Any]]
        )
        for document in documents {
            #expect(document["CFBundleTypeRole"] as? String == "Viewer")
            #expect(document["LSHandlerRank"] as? String == "Alternate")
        }
        let types = documents.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        var extensions: Set<String> = []
        for identifier in types {
            if let declaration = imported.first(where: { $0["UTTypeIdentifier"] as? String == identifier }) {
                let tags = declaration["UTTypeTagSpecification"] as? [String: Any]
                extensions.formUnion(tags?["public.filename-extension"] as? [String] ?? [])
            } else {
                extensions.insert(try #require(UTType(identifier)?.preferredFilenameExtension))
            }
        }
        #expect(extensions == Set(WorkoutImporterFactory.supportedExtensions + ["zip"]))
    }

    private func waitUntil(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
        for await isMet in Observations(condition) where isMet { return }
    }
}
