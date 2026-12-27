import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The import screen's lifecycle, driven through `AppState` against a small
/// synthetic Strava archive.
///
/// Scanning and importing are `RunPlayCore`'s to prove. Proven here is what
/// the screen does with the outcome: above all, that a cancelled import ends on a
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

    /// Open the import screen over a synthetic archive of three running
    /// activities, the way a finished scan would.
    private func presentArchiveReview(on appState: AppState) throws -> BatchImportSession {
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
        let session = BatchImportSession(
            fileURL: zip,
            source: .strava(WorkoutArchiveScanResult(
                candidates: candidates,
                diagnostics: WorkoutArchiveScanDiagnostics(archiveName: "export.zip"),
                isRecognizedStravaExport: true
            ))
        )
        appState.imports.batchSession = session
        return session
    }

    /// Await the import task instead of polling the screen's phase.
    private func waitForTerminalPhase(_ appState: AppState) async {
        await appState.imports.batchTask?.value
    }

    private static let nothingSaved = "Nothing was saved. Your library was left unchanged."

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

    @Test func testCancellingAfterStagingKeepsTheScreenOnACancelledReport() async throws {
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
                if session.progress.completedCount >= 1 {
                    appState.imports.cancelBatchImport()
                }
            }
        )
        defer { cancelOnceStaged.cancel() }

        appState.imports.confirmBatchImport()
        await waitForTerminalPhase(appState)

        // The screen stays open on a report until the user closes it.
        let open = try #require(appState.imports.batchSession, "a cancelled import must not close the screen")
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(report.wasCancelled)
        #expect(report.importedCount == 0)
        #expect(session.progress.completedCount >= 1, "an activity had been staged when the cancel landed")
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
        _ = try presentArchiveReview(on: appState)

        // The task has not started when the cancel arrives, so the service
        // stops before it opens the archive.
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

    @Test func testTheReportCountsTheRunsThatTheScanCouldNotRead() {
        var report = WorkoutBatchImportReport()
        report.unreadableInScanCount = 2
        #expect(BatchImportView.lines(of: report, correctsElevation: false) == ["2 runs could not be read."])
    }

    @Test func testANormalCompletionEndsOnTheImportedCount() async throws {
        let appState = makeAppState(announcer: RecordingAccessibilityAnnouncer())
        _ = try presentArchiveReview(on: appState)

        appState.imports.confirmBatchImport()
        await waitForTerminalPhase(appState)

        let open = try #require(appState.imports.batchSession)
        #expect(open.phase == .report)
        let report = try #require(open.report)
        #expect(!report.wasCancelled)
        #expect(!report.commitFailed)
        #expect(report.importedCount == 3)
        #expect(BatchImportView.title(of: report) == "Imported 3 runs")
        #expect(BatchImportView.lines(of: report, correctsElevation: false).isEmpty)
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
        appState.closeErrorAlert()
        _ = try presentArchiveReview(on: appState)
        appState.imports.confirmBatchImport()
        await waitForTerminalPhase(appState)

        let report = try #require(appState.imports.batchSession?.report)
        #expect(report.importedCount == 3)
        #expect(report.errorMessage?.contains(stored.id.uuidString) == true)
        #expect(appState.workouts.count == 4)
    }
}
