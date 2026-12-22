import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The Strava archive sheet's import lifecycle, driven through `AppState`
/// against a small synthetic archive.
///
/// Scanning and importing are `RunPlayCore`'s to prove. Proven here is what
/// the sheet does with the outcome: above all, that a cancelled import ends on a
/// report that says nothing was saved instead of closing without a word.
@Suite final class AppStateArchiveImportTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateArchiveImportTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Fixtures

    private func makeAppState(announcer: any AccessibilityAnnouncing) -> AppState {
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        return AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: WorkoutImportService(),
            archiveService: StravaArchiveService(),
            accessibilityAnnouncer: announcer
        )
    }

    /// A GPX run whose content differs from its siblings', so none is skipped as
    /// a duplicate of another.
    private static func gpx(name: String, latitude: Double) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest">
          <trk><name>\(name)</name><trkseg>
            <trkpt lat="\(latitude)" lon="-122.42"><ele>10</ele><time>2024-01-01T08:00:00Z</time></trkpt>
            <trkpt lat="\(latitude + 0.001)" lon="-122.42"><ele>12</ele><time>2024-01-01T08:00:30Z</time></trkpt>
            <trkpt lat="\(latitude + 0.002)" lon="-122.419"><ele>11</ele><time>2024-01-01T08:01:00Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """.utf8)
    }

    /// Open the review sheet over a synthetic archive of three running
    /// activities, the way a finished scan would.
    private func presentArchiveReview(on appState: AppState) throws -> ArchiveImportSession {
        let activities = (1...3).map { index in
            (path: "activities/\(index).gpx", data: Self.gpx(name: "Run \(index)", latitude: 37.0 + Double(index) * 0.01))
        }
        let zip = tempDir.appendingPathComponent("export.zip")
        try StoredZip.build(activities).write(to: zip)

        let candidates = activities.enumerated().map { offset, activity in
            WorkoutArchiveCandidate(
                id: "activity-\(offset + 1)",
                archiveRelativePath: activity.path,
                providerActivityID: "\(offset + 1)",
                activityName: "Run \(offset + 1)",
                activityType: "Run",
                format: .gpx,
                status: .ready,
                isSelectedByDefault: true,
                archiveOrder: offset
            )
        }
        let session = ArchiveImportSession(
            archiveURL: zip,
            scanResult: WorkoutArchiveScanResult(
                candidates: candidates,
                diagnostics: WorkoutArchiveScanDiagnostics(archiveName: "export.zip"),
                isRecognizedStravaExport: true
            ),
            securityScoped: false
        )
        appState.imports.archiveSession = session
        return session
    }

    /// Await the import task instead of polling the sheet's phase.
    private func waitForTerminalPhase(_ appState: AppState) async {
        await appState.imports.archiveTask?.value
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

    // MARK: - Lifecycle

    @Test func testCancellingAfterStagingKeepsTheSheetOnACancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        let session = try presentArchiveReview(on: appState)

        // Cancel from an observation of progress once an activity is staged.
        // That fixes the cancel at a point of the pass, after staging and before
        // the commit, instead of racing it.
        let cancelOnceStaged = ObservationRecorder()
        cancelOnceStaged.start(
            read: { _ = session.progress },
            onChange: {
                if session.progress.stagedCount >= 1 {
                    appState.imports.cancelArchiveImport()
                }
            }
        )
        defer { cancelOnceStaged.cancel() }

        appState.imports.confirmArchiveImport()
        await waitForTerminalPhase(appState)

        // The sheet stays open on a report until the user dismisses it.
        let open = try #require(appState.imports.archiveSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.importedCount == 0)
        #expect(
            report.items.contains { $0.status == .ready },
            "an activity had been staged when the cancel landed"
        )
        #expect(BatchImportReportPresentation.archiveTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.archiveNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")

        appState.imports.dismissArchiveSession()
        #expect(appState.imports.archiveSession == nil)
        #expect(!appState.isModalPresentationActive)
    }

    @Test func testCancellingBeforeAnythingIsStagedEndsOnTheSameCancelledReport() async throws {
        let announcer = RecordingAccessibilityAnnouncer()
        let appState = makeAppState(announcer: announcer)
        _ = try presentArchiveReview(on: appState)

        // The task has not started when the cancel arrives, so the service
        // stops before it opens the archive.
        appState.imports.confirmArchiveImport()
        let importTask = appState.imports.archiveTask
        appState.imports.cancelArchiveImport()
        await importTask?.value

        let open = try #require(appState.imports.archiveSession, "a cancelled import must not close the sheet")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.items.isEmpty, "nothing had been staged")
        #expect(BatchImportReportPresentation.archiveTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.archiveNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )

        await assertLibraryUntouched(appState)
        #expect(appState.operationState == .idle)
        #expect(appState.isModalPresentationActive, "the report is the open sheet")
        #expect(announcer.messages == ["Import cancelled."], "announced once, when the report appears")
    }

    @Test func testANormalCompletionStillEndsOnImportComplete() async throws {
        let appState = makeAppState(announcer: RecordingAccessibilityAnnouncer())
        _ = try presentArchiveReview(on: appState)

        appState.imports.confirmArchiveImport()
        await waitForTerminalPhase(appState)

        let open = try #require(appState.imports.archiveSession)
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(!report.wasCancelled)
        #expect(!report.commitFailed)
        #expect(report.importedCount == 3)
        #expect(BatchImportReportPresentation.archiveTitle(for: report) == "Import Complete")
        #expect(BatchImportReportPresentation.archiveNotice(for: report) == nil)
        #expect(appState.workouts.count == 3)
    }

    /// The library is read again after the commit. What it could not read of
    /// another run is shown beside the result.
    @Test func testADamagedRunIsReportedAfterTheImport() async throws {
        let stored = RunWorkout(metadata: WorkoutMetadata(name: "Stored"), source: .gpx)
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        try store.save(WorkoutLibraryState(workoutIDs: [stored.id]), writing: [stored])
        try store.damageSummary(of: stored.id)

        let appState = makeAppState(announcer: RecordingAccessibilityAnnouncer())
        await appState.start()
        appState.showingError = false
        _ = try presentArchiveReview(on: appState)
        appState.imports.confirmArchiveImport()
        await waitForTerminalPhase(appState)

        let open = try #require(appState.imports.archiveSession)
        #expect(open.report?.importedCount == 3)
        #expect(open.errorMessage?.contains(stored.id.uuidString) == true)
        #expect(appState.workouts.count == 4)
    }
}

// MARK: - Synthetic archive
