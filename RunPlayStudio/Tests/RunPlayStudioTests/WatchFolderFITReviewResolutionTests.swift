import XCTest
import RunPlayCore
import RunPlayPlatform
@testable import RunPlayStudio

/// A multi-session FIT file that a watch folder queues for review leaves the
/// queue only when its review imports. The tests drive the banner's Review…
/// action and the review sheet's import, cancel and dismiss calls on a real
/// `AppState`, then read the persisted watch-folder state.
@MainActor
final class WatchFolderFITReviewResolutionTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var watchedDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WatchFolderFITReview-\(UUID().uuidString)")
        watchedDir = tempDir.appendingPathComponent("watched")
        try? FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testImportingTheReviewedSessionsResolvesTheQueuedFile() async throws {
        let appState = makeAppState()
        let coordinator = try await queueTwoSessionFIT(in: appState)
        let session = try await openReview(from: coordinator, in: appState)

        appState.imports.confirmFITSessionImport()
        await waitFor("the import report") { session.phase == .report }
        XCTAssertEqual(session.report?.importedCount, 2)
        appState.imports.dismissFITSessionImport()

        XCTAssertNil(coordinator.pendingReviewBanner)
        XCTAssertEqual(persistedPendingReviewCount(), 0, "the reviewed file leaves the persisted queue")
        coordinator.shutdown()

        let relaunched = makeCoordinator()
        relaunched.start()
        XCTAssertNil(relaunched.pendingReviewBanner, "a reviewed file is not offered again")
        relaunched.shutdown()
    }

    func testCancellingTheReviewKeepsTheFileQueued() async throws {
        let appState = makeAppState()
        let coordinator = try await queueTwoSessionFIT(in: appState)
        _ = try await openReview(from: coordinator, in: appState)

        appState.imports.cancelFITSessionImport()

        XCTAssertNil(appState.imports.fitSessionImportSession)
        XCTAssertEqual(persistedPendingReviewCount(), 1, "cancel defers the review")
        coordinator.shutdown()

        let relaunched = makeCoordinator()
        relaunched.start()
        XCTAssertEqual(relaunched.pendingReviewBanner?.fileName, "multi.fit")
        relaunched.shutdown()
    }

    /// A queued file can be rewritten before its review opens. The sheet
    /// reviews and imports the new content, so the resolver must drop the
    /// entry the file was queued under (the old content's hash) and ledger
    /// the content that was imported, or the banner offers the file again.
    func testAFileRewrittenWhileQueuedLeavesTheQueueOnceItsNewContentIsReviewed() async throws {
        let appState = makeAppState()
        let coordinator = try await queueTwoSessionFIT(in: appState)
        let rewritten = FITFixtureBuilder.buildRunningPlusCyclingSessions()
        try rewritten.write(to: watchedDir.appendingPathComponent("multi.fit"), options: .atomic)

        let session = try await openReview(from: coordinator, in: appState)
        appState.imports.confirmFITSessionImport()
        await waitFor("the import report") { session.phase == .report }
        XCTAssertGreaterThan(session.report?.importedCount ?? 0, 0)
        appState.imports.dismissFITSessionImport()

        XCTAssertNil(coordinator.pendingReviewBanner)
        XCTAssertEqual(persistedPendingReviewCount(), 0, "the entry queued under the old content leaves too")
        let ledger = FileWatchFolderStore(rootURL: watchStoreRoot).loadOrEmpty().states.flatMap(\.ledger)
        XCTAssertEqual(
            ledger.map(\.contentSHA256),
            [CryptoKitContentDigest().sha256Hex(of: rewritten)],
            "the reviewed content is ledgered, the old content is not"
        )
        coordinator.shutdown()

        let relaunched = makeCoordinator()
        relaunched.start()
        XCTAssertNil(relaunched.pendingReviewBanner, "a reviewed file is not offered again")
        relaunched.shutdown()
    }

    func testTheReviewIsDoneOnlyWhenItsImportSavedSomethingOrFoundOnlyDuplicates() {
        let id = UUID()
        typealias Model = WorkoutImportModel
        func item(_ status: FITSessionCandidateStatus) -> FITSessionImportItemResult {
            FITSessionImportItemResult(candidateID: UUID().uuidString, sourceIndex: 0, sessionName: "Run", status: status)
        }
        XCTAssertEqual(Model.watchFolderReviewOutcome(of: .init(importedWorkoutIDs: [id, UUID()])), .imported, "every session")
        XCTAssertEqual(
            Model.watchFolderReviewOutcome(of: .init(items: [item(.ready), item(.parseFailed)], importedWorkoutIDs: [id])),
            .imported,
            "the sessions that could be saved"
        )
        XCTAssertEqual(
            Model.watchFolderReviewOutcome(of: .init(importedWorkoutIDs: [id], wasCancelled: true)),
            .imported,
            "a cancel that lost the race to the commit"
        )
        XCTAssertEqual(
            Model.watchFolderReviewOutcome(of: .init(items: [item(.duplicate), item(.duplicate)])),
            .skippedDuplicate,
            "every selected session was already in the library"
        )
        XCTAssertNil(Model.watchFolderReviewOutcome(of: .init(items: [item(.parseFailed), item(.parseFailed)])), "nothing could be saved")
        XCTAssertNil(Model.watchFolderReviewOutcome(of: .init(items: [item(.duplicate), item(.parseFailed)])), "a duplicate beside a failure")
        XCTAssertNil(Model.watchFolderReviewOutcome(of: .init()), "nothing was reviewed")
        XCTAssertNil(Model.watchFolderReviewOutcome(of: .init(wasCancelled: true)), "rolled back")
        XCTAssertNil(Model.watchFolderReviewOutcome(of: .init(items: [item(.ready)], commitFailed: true)), "not saved")
    }

    // MARK: - Helpers

    private var watchStoreRoot: URL { tempDir.appendingPathComponent("watch") }

    private var policy: WatchFolderScanPolicy {
        WatchFolderScanPolicy(pollInterval: 3600, settleInterval: 0)
    }

    private func makeAppState() -> AppState {
        let store = FileWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: WorkoutImportService(),
            fitSessionService: FITSessionImportService(digest: CryptoKitContentDigest()),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        appState.imports.attachWatchFolderCoordinator(
            store: FileWatchFolderStore(rootURL: watchStoreRoot),
            digest: CryptoKitContentDigest(),
            policy: policy
        )
        return appState
    }

    /// A coordinator over the same persisted state, as at the next launch.
    private func makeCoordinator() -> WatchFolderCoordinator {
        WatchFolderCoordinator(
            store: FileWatchFolderStore(rootURL: watchStoreRoot),
            digest: CryptoKitContentDigest(),
            policy: policy
        )
    }

    /// Adds the watch folder, drops a two-run FIT file into it, and waits
    /// until the coordinator queues it for review.
    private func queueTwoSessionFIT(in appState: AppState) async throws -> WatchFolderCoordinator {
        let coordinator = try XCTUnwrap(appState.imports.watchFolderCoordinator)
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        try FITFixtureBuilder.buildTwoRunningSessions()
            .write(to: watchedDir.appendingPathComponent("multi.fit"), options: .atomic)
        coordinator.importExistingNow()
        await waitFor("the review banner") { coordinator.pendingReviewBanner != nil }
        XCTAssertEqual(coordinator.pendingReviewBanner?.fileName, "multi.fit")
        XCTAssertEqual(persistedPendingReviewCount(), 1)
        XCTAssertTrue(appState.workouts.isEmpty)
        return coordinator
    }

    /// The banner's Review… action, then the sheet's review phase.
    private func openReview(
        from coordinator: WatchFolderCoordinator,
        in appState: AppState
    ) async throws -> FITSessionImportSession {
        coordinator.presentPendingReview()
        await waitFor("the review sheet") {
            appState.imports.fitSessionImportSession?.phase == .reviewing
        }
        return try XCTUnwrap(appState.imports.fitSessionImportSession)
    }

    private func persistedPendingReviewCount() -> Int {
        FileWatchFolderStore(rootURL: watchStoreRoot).loadOrEmpty().states
            .reduce(0) { $0 + $1.pendingReview.count }
    }

    private func waitFor(
        _ what: String,
        timeout: TimeInterval = 10,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for \(what)")
    }
}
