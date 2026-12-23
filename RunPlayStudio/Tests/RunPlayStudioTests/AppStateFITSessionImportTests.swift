import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Routing between direct FIT import and the multi-session review sheet.
@MainActor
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
        let store = FileWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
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
        appState.imports.confirmFITSessionImport()
        await waitForTerminalPhase(appState)
    }

    /// Wait for the sheet to reach a terminal phase, or to be dismissed.
    private func waitForTerminalPhase(_ appState: AppState) async {
        for _ in 0..<400 {
            if appState.imports.fitSessionImportSession?.phase == .report
                || appState.imports.fitSessionImportSession == nil {
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("FIT session import did not reach a terminal phase")
    }

    // MARK: - Routing

    @Test func testNonFITFileStillImportsDirectly() async throws {
        let appState = makeAppState()
        let url = try writeJSONWorkout()

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.fitSessionImportSession == nil, "JSON must never reach the FIT scanner")
        #expect(appState.workouts.count == 1)
        #expect(appState.operationState == .idle)
    }

    @Test func testSingleSessionFITImportsDirectlyWithoutAReviewSheet() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildSampleRunWithSession(elapsedSeconds: 290, timerSeconds: 290),
            named: "single.fit"
        )

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.source == .fit)
        #expect(appState.operationState == .idle)
    }

    @Test func testMultiSessionFITOpensTheReviewSheet() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")

        await appState.imports.importWorkout(from: url)

        let session = try #require(appState.imports.fitSessionImportSession)
        #expect(session.phase == .reviewing)
        #expect(session.scanResult.candidates.count == 2)
        #expect(session.selectedCount == 2)
        #expect(appState.operationState == .idle)
        #expect(
            appState.workouts.isEmpty,
            "Nothing may be imported before the user confirms"
        )
    }

    @Test func testMixedSportReviewDisablesTheUnsupportedSession() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildRunningPlusCyclingSessions(),
            named: "mixed.fit"
        )

        await appState.imports.importWorkout(from: url)

        let session = try #require(appState.imports.fitSessionImportSession)
        #expect(session.scanResult.candidates.count == 2)
        #expect(session.isSelectable(session.scanResult.candidates[0]))
        #expect(
            !session.isSelectable(session.scanResult.candidates[1]),
            "Cycling stays visible but not selectable"
        )
        #expect(session.selectedCount == 1)

        // Force-selecting a disabled row is a no-op.
        session.setSelected(true, for: session.scanResult.candidates[1])
        #expect(session.selectedCount == 1)
    }

    @Test func testInvalidFITFileUsesTheExistingImportErrorPath() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildInvalidDataType(), named: "broken.fit")

        await appState.imports.importWorkout(from: url)

        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(appState.showingError)
        #expect(appState.errorMessage != nil)
        #expect(appState.operationState == .idle)
    }

    // MARK: - Selection controls

    @Test func testSelectNoneAndSelectAllImportable() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildRunningPlusCyclingSessions(),
            named: "mixed.fit"
        )
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        session.selectNone()
        #expect(session.selectedCount == 0)
        #expect(!session.canImport)

        session.selectAllImportable()
        #expect(session.selectedCount == 1, "Only importable rows are selected")
        #expect(session.canImport)
    }

    @Test func testCandidatesAreDisplayedInFITSourceOrder() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        #expect(session.displayedCandidates.map(\.sourceIndex) == [0, 1])
        #expect(
            session.displayedCandidates.map(\.providerActivityID) == session.scanResult.candidates.map(\.providerActivityID)
        )
    }

    @Test func testSelectionSummaryReportsImportableCount() async throws {
        let appState = makeAppState()
        let url = try writeFixture(
            FITFixtureBuilder.buildRunningPlusCyclingSessions(),
            named: "mixed.fit"
        )
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        #expect(
            session.selectionAccessibilityValue == "1 of 1 importable sessions selected"
        )
        session.selectNone()
        #expect(
            session.selectionAccessibilityValue == "0 of 1 importable sessions selected"
        )
    }

    // MARK: - Import

    @Test func testImportingBothSessionsCommitsAtomicallyAndSelectsTheNewest() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.fitSessionImportSession != nil)

        await importAndWaitForReport(appState)

        let session = try #require(appState.imports.fitSessionImportSession)
        let report = try #require(session.report)
        #expect(report.importedCount == 2)
        #expect(!report.commitFailed)
        #expect(!report.wasCancelled)
        #expect(BatchImportReportPresentation.fitTitle(for: report) == "Import Complete")
        #expect(BatchImportReportPresentation.fitNotice(for: report) == nil)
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
        appState.imports.dismissFITSessionImport()
        #expect(appState.workouts.count == 2)

        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)
        #expect(session.scanResult.duplicateCount == 2)
        #expect(session.selectedCount == 0)
    }

    // MARK: - Lifecycle

    @Test func testCancellingReviewImportsNothing() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.fitSessionImportSession != nil)

        appState.imports.cancelFITSessionImport()

        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(appState.workouts.isEmpty)
        #expect(appState.operationState == .idle)
    }

    /// Assert the library holds nothing, in memory and on disk. A library that
    /// was never written has no manifest, which is exactly the state an import
    /// that rolled back leaves behind.
    private func assertLibraryUntouched(
        _ appState: AppState,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(appState.workouts.isEmpty, "a cancelled import must add nothing", sourceLocation: sourceLocation)
        let store = FileWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        let error = #expect(
            throws: (any Error).self,
            "a cancelled import must write no manifest",
            sourceLocation: sourceLocation
        ) {
            try store.loadManifest()
        }
        if let error, !isManifestMissing(error) {
            Issue.record("unexpected error: \(error)", sourceLocation: sourceLocation)
        }
        let hasActiveBatch = await appState.storeActor?.hasActiveBatch
        #expect(hasActiveBatch == false, "a cancelled import must release the batch", sourceLocation: sourceLocation)
    }

    private func isManifestMissing(_ error: any Error) -> Bool {
        if case WorkoutLibraryError.manifestMissing = error { return true }
        return false
    }

    @Test func testCancellingAfterStagingKeepsTheSheetOnACancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        // Cancel from an observation of progress once a session is staged. That
        // fixes the cancel at a point of the pass, after staging and before the
        // commit, instead of racing it.
        let cancelOnceStaged = ObservationRecorder()
        cancelOnceStaged.start(
            read: { _ = session.progress },
            onChange: {
                if session.progress.stagedCount >= 1 {
                    appState.imports.cancelFITSessionImport()
                }
            }
        )
        defer { cancelOnceStaged.cancel() }

        await importAndWaitForReport(appState)

        // The sheet stays open on a report until the user dismisses it.
        let open = try #require(appState.imports.fitSessionImportSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.importedCount == 0)
        #expect(BatchImportReportPresentation.fitTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.fitNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )

        // A session that had staged was rolled back, so it is never "Imported".
        let staged = report.items.filter { $0.status == .ready }
        #expect(!staged.isEmpty, "a session had been staged when the cancel landed")
        for item in staged {
            #expect(BatchImportReportPresentation.fitItemLabel(item, in: report) == "Not saved")
        }

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")

        appState.imports.dismissFITSessionImport()
        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(!appState.isModalPresentationActive)
    }

    @Test func testCancellingBeforeAnythingIsStagedEndsOnTheSameCancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        #expect(appState.imports.fitSessionImportSession != nil)

        // The task has not started when the cancel arrives, so the service
        // stops before it stages anything.
        appState.imports.confirmFITSessionImport()
        appState.imports.cancelFITSessionImport()
        await waitForTerminalPhase(appState)

        let open = try #require(appState.imports.fitSessionImportSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.items.isEmpty, "nothing had been staged")
        #expect(BatchImportReportPresentation.fitTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.fitNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")
    }

    @Test func testOpenImportedRunSelectsTheReportedWorkout() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        await importAndWaitForReport(appState)
        let expected = try #require(appState.imports.fitSessionImportSession?.report?.selectedWorkoutID)

        appState.imports.viewMostRecentFITImportedRun()

        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(appState.selectedWorkout?.id == expected)
        #expect(appState.workspaceMode == .workout)
    }

    @Test func testOpenAllRunsShowsTheLibraryWorkspace() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        await importAndWaitForReport(appState)

        appState.imports.showAllRunsAfterFITImport()

        #expect(appState.imports.fitSessionImportSession == nil)
        #expect(appState.workspaceMode == .workoutLibrary)
    }

    // MARK: - Modal command blocking

    @Test func testASecondImportCannotStartWhileTheReviewSheetIsOpen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        let jsonURL = try writeJSONWorkout()
        await appState.imports.importWorkout(from: jsonURL)

        #expect(appState.workouts.isEmpty)
        #expect(appState.imports.fitSessionImportSession === session)
    }

    @Test func testArchiveImportCannotStartWhileFITReviewSheetIsOpen() async throws {
        let appState = makeAppState()
        let url = try writeFixture(FITFixtureBuilder.buildTwoRunningSessions(), named: "multi.fit")
        await appState.imports.importWorkout(from: url)
        let session = try #require(appState.imports.fitSessionImportSession)

        // Even with a plausible archive path, the FIT review sheet must block
        // archive import from starting a second modal flow.
        let archiveURL = tempDir.appendingPathComponent("export.zip")
        try Data([0x50, 0x4B, 0x05, 0x06]).write(to: archiveURL)
        appState.imports.beginArchiveImport(from: archiveURL)

        // The archive service is available, so an archive import that started
        // would set `.scanningArchive` before this call returned; one that was
        // refused for a missing service would present an error.
        #expect(appState.imports.fitSessionImportSession === session)
        #expect(appState.imports.archiveSession == nil)
        #expect(appState.operationState == .idle)
        #expect(!appState.showingError)
    }
}
