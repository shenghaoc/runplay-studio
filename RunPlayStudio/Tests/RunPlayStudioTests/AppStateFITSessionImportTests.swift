import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Routing between direct FIT import and the import screen for several runs.
@Suite final class AppStateFITSessionImportTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateFITSessionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeAppState(
        announcer: any AccessibilityAnnouncing = RecordingAccessibilityAnnouncer()
    ) -> AppState {
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: WorkoutImportService(),
            archiveService: StravaArchiveService(),
            fitSessionService: FITSessionImportService(digest: CryptoKitContentDigest()),
            accessibilityAnnouncer: announcer
        )
    }

    private func writeFixture(_ data: Data, named name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func writeJSONWorkout() throws -> URL {
        var points: [RoutePoint] = []
        for index in 0..<12 {
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + Double(index) * 10),
                latitude: 37.0 + Double(index) * 0.0005,
                longitude: -122.0,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(index) * 50,
                elapsedSeconds: Double(index) * 10
            ))
        }
        let workout = RunWorkout(
            metadata: WorkoutMetadata(
                name: "JSON Run",
                startDate: Date(timeIntervalSince1970: 1_000_000)
            ),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 550, totalElapsedSeconds: 110)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = tempDir.appendingPathComponent("run.json")
        try encoder.encode(workout).write(to: url, options: .atomic)
        return url
    }

    private func importAndWaitForReport(_ appState: AppState) async {
        appState.imports.confirmBatchImport()
        await waitForTerminalPhase(appState)
    }

    /// Await the import task instead of polling the screen's phase.
    private func waitForTerminalPhase(_ appState: AppState) async {
        await appState.imports.batchTask?.value
    }

    private static let nothingSaved = "Nothing was saved. Your library was left unchanged."

    // MARK: - Routing

    @Test func testNonFITFileStillImportsDirectly() async throws {
        let appState = makeAppState()
        let url = try writeJSONWorkout()

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.batchSession == nil, "JSON must never reach the FIT scanner")
        #expect(appState.workouts.count == 1)
        #expect(appState.operationState == .idle)
    }

    @Test func testSingleSessionFITImportsDirectlyWithoutTheImportScreen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildSampleRunWithSession(elapsedSeconds: 290, timerSeconds: 290),
            named: "single.fit"
        )

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.batchSession == nil)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.source == .fit)
        #expect(appState.operationState == .idle)
    }

    @Test func testMultiSessionFITOpensTheImportScreen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")

        await appState.imports.importWorkout(from: url)

        let session = try #require(appState.imports.batchSession)
        #expect(session.phase == .reviewing)
        #expect(session.counts == WorkoutBatchScanCounts(newCount: 2))
        #expect(appState.operationState == .idle)
        #expect(
            appState.workouts.isEmpty,
            "Nothing may be imported before the user confirms"
        )
    }

    @Test func testMixedSportFileOffersOnlyTheRun() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildRunningPlusCyclingSessions(),
            named: "mixed.fit"
        )

        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.batchSession)
        #expect(session.counts == WorkoutBatchScanCounts(newCount: 1), "cycling is in none of the counts")

        await importAndWaitForReport(appState)
        #expect(appState.workouts.count == 1)
    }

    @Test func testInvalidFITFileUsesTheExistingImportErrorPath() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildInvalidDataType(), named: "broken.fit")

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.batchSession == nil)
        #expect(appState.showingError)
        #expect(appState.errorMessage != nil)
        #expect(appState.operationState == .idle)
    }

    // MARK: - Import

    @Test func testImportingBothSessionsCommitsAtomicallyAndSelectsTheNewest() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.batchSession != nil)

        await importAndWaitForReport(appState)

        let session = try #require(appState.imports.batchSession)
        let report = try #require(session.report)
        #expect(report.importedCount == 2)
        #expect(!report.commitFailed)
        #expect(!report.wasCancelled)
        #expect(BatchImportView.title(of: report) == "Imported 2 runs")
        #expect(appState.workouts.count == 2)
        #expect(appState.libraryWorkoutIDs.count == 2)
        #expect(appState.hasPersistedLibrary)
        #expect(appState.operationState == .idle)

        let newest = appState.workouts.max {
            ($0.metadata.startDate ?? .distantPast) < ($1.metadata.startDate ?? .distantPast)
        }
        #expect(appState.selectedWorkout?.id == newest?.id)

        for workout in appState.workouts {
            #expect(workout.importProvenance?.provider == .fitMultiSessionFile)
            #expect(workout.importProvenance?.sourceContainerSHA256 != nil)
        }
    }

    @Test func testReimportingTheSameFileMarksBothSessionsAlreadyImported() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        await importAndWaitForReport(appState)
        appState.imports.dismissBatchImport()
        #expect(appState.workouts.count == 2)

        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.batchSession)
        #expect(session.counts == WorkoutBatchScanCounts(alreadyImportedCount: 2))

        // With no new run there is nothing to import.
        appState.imports.confirmBatchImport()
        #expect(session.phase == .reviewing)
    }

    // MARK: - Lifecycle

    @Test func testCancellingReviewImportsNothing() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.batchSession != nil)

        appState.imports.cancelBatchImport()

        #expect(appState.imports.batchSession == nil)
        #expect(appState.workouts.isEmpty)
        #expect(appState.operationState == .idle)
    }

    /// Assert the library holds nothing, in memory and on disk. Nothing saved
    /// is exactly the state an import that rolled back leaves behind.
    private func assertLibraryUntouched(
        _ appState: AppState,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(appState.workouts.isEmpty, "a cancelled import must add nothing", sourceLocation: sourceLocation)
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        do {
            let saved = try store.loadState()
            #expect(saved == nil, "a cancelled import must save nothing", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error: \(error)", sourceLocation: sourceLocation)
        }
        let hasActiveBatch = await appState.storeActor?.hasActiveBatch
        #expect(hasActiveBatch == false, "a cancelled import must release the batch", sourceLocation: sourceLocation)
    }

    @Test func testCancellingAfterStagingKeepsTheScreenOnACancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.batchSession)

        // Cancel from an observation of progress once a session is staged. That
        // fixes the cancel at a point of the pass, after staging and before the
        // commit, instead of racing it.
        let cancelOnceStaged = ObservationRecorder()
        cancelOnceStaged.start(
            read: { _ = session.progress },
            onChange: {
                if session.progress.completedCount >= 1 {
                    appState.imports.cancelBatchImport()
                }
            }
        )
        defer { cancelOnceStaged.cancel() }

        await importAndWaitForReport(appState)

        // The screen stays open on a report until the user closes it.
        let open = try #require(appState.imports.batchSession, "a cancelled import must not close the screen")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.importedCount == 0)
        // A run that had staged was rolled back, so the report never says "Imported".
        #expect(session.progress.completedCount >= 1, "a run had been staged when the cancel landed")
        #expect(BatchImportView.title(of: report) == "Import Cancelled")
        #expect(BatchImportView.lines(of: report, correctsElevation: false) == [Self.nothingSaved])

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open screen")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")

        appState.imports.dismissBatchImport()
        #expect(appState.imports.batchSession == nil)
        #expect(!appState.isModalPresentationActive)
    }

    @Test func testCancellingBeforeAnythingIsStagedEndsOnTheSameCancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.batchSession != nil)

        // The task has not started when the cancel arrives, so the service
        // stops before it stages anything.
        appState.imports.confirmBatchImport()
        let importTask = appState.imports.batchTask
        appState.imports.cancelBatchImport()
        await importTask?.value

        let open = try #require(appState.imports.batchSession, "a cancelled import must not close the screen")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(open.progress.completedCount == 0, "nothing had been staged")
        #expect(BatchImportView.title(of: report) == "Import Cancelled")
        #expect(BatchImportView.lines(of: report, correctsElevation: false) == [Self.nothingSaved])

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open screen")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")
    }

    // MARK: - Modal command blocking

    @Test func testASecondImportCannotStartWhileTheImportScreenIsOpen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.batchSession)

        let jsonURL = try writeJSONWorkout()
        await appState.imports.importWorkout(from: jsonURL)

        #expect(appState.workouts.isEmpty)
        #expect(appState.imports.batchSession === session)
    }

    @Test func testArchiveImportCannotStartWhileTheImportScreenIsOpen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.batchSession)

        // Even with a plausible archive path, the open import screen must
        // block an archive import from starting a second one.
        let archiveURL = tempDir.appendingPathComponent("export.zip")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: archiveURL)
        appState.imports.beginArchiveImport(from: archiveURL, as: .strava)

        // The archive service is available, so an archive import that started
        // would set `.scanning` before this call returned; one that was
        // refused for a missing service would present an error.
        #expect(appState.imports.batchSession === session)
        #expect(appState.imports.batchScan == nil)
        #expect(appState.operationState == .idle)
        #expect(!appState.showingError)
    }
}
