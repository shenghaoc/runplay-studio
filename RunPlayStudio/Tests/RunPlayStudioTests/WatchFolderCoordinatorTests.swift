import XCTest
import RunPlayCore
import RunPlayPlatform
@testable import RunPlayStudio

/// Watch-folder coordinator state machine: add/remove/pause, ledgering,
/// dedupe, FIT review queueing, and non-modal failure surfacing.
///
/// These tests inject a stub digest and never wait on real poll timers;
/// `importExistingNow()` and direct scan-pass invocation drive the same
/// code paths the poll loop uses.
@MainActor
final class WatchFolderCoordinatorTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var libraryRoot: URL!
    nonisolated(unsafe) private var watchedDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WatchFolderCoordinator-\(UUID().uuidString)")
        libraryRoot = tempDir.appendingPathComponent("library")
        watchedDir = tempDir.appendingPathComponent("watched")
        try? FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - Helpers

    /// Deterministic stand-in for SHA-256 that keeps `ContentDigesting`'s
    /// contract: lowercase hex, 64 digits, a pure function of every byte.
    /// FNV-1a-64 over the content, written four times with a different seed.
    private struct ContentHexDigest: ContentDigesting {
        func sha256Hex(of data: Data) -> String {
            (0..<4).map { lane in
                var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(lane)
                for byte in data {
                    hash ^= UInt64(byte)
                    hash = hash &* 0x0000_0100_0000_01b3
                }
                let hex = String(hash, radix: 16)
                return String(repeating: "0", count: 16 - hex.count) + hex
            }.joined()
        }
    }

    private final class ImportRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        private var results: [WatchFolderExecutionResult]
        private var nextIndex = 0

        init(results: [WatchFolderExecutionResult]) {
            self.results = results
        }

        func record(url: URL) -> WatchFolderExecutionResult {
            lock.lock()
            urls.append(url)
            let result = nextIndex < results.count
                ? results[nextIndex]
                : .imported
            nextIndex += 1
            lock.unlock()
            return result
        }

        var recordedURLs: [URL] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }
    }

    /// Collects announcement events so aggregation can be asserted.
    private final class AnnouncementCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [AccessibilityAnnouncementEvent] = []

        func record(_ event: AccessibilityAnnouncementEvent) {
            lock.lock()
            events.append(event)
            lock.unlock()
        }

        var collected: [AccessibilityAnnouncementEvent] {
            lock.lock()
            defer { lock.unlock() }
            return events
        }
    }

    private struct AnnouncementCollectorBox: @unchecked Sendable {
        let collector: AnnouncementCollector
    }

    /// Adds a folder and then asks for its existing files, since adding a
    /// folder only baselines them (#179).
    private func addFolderImportingExisting(_ coordinator: WatchFolderCoordinator, url: URL) -> Bool {
        let added = coordinator.addFolder(url: url)
        coordinator.importExistingNow()
        return added
    }

    private func makeCoordinator(
        importResults: [WatchFolderExecutionResult] = [],
        maxFileBytes: Int? = nil,
        maxLedgerEntries: Int? = nil,
        watcherFactory: @escaping () -> any DirectoryWatching = { NoopDirectoryWatcher() }
    ) -> (coordinator: WatchFolderCoordinator, recorder: ImportRecorder, announcements: AnnouncementCollector) {
        let recorder = ImportRecorder(results: importResults)
        let collector = AnnouncementCollector()
        var policy = WatchFolderScanPolicy(
            pollInterval: 3600, // effectively never fires during a test
            settleInterval: 0
        )
        if let maxFileBytes {
            policy.maxFileBytes = maxFileBytes
        }
        if let maxLedgerEntries {
            policy.maxLedgerEntriesPerFolder = maxLedgerEntries
        }
        let coordinator = WatchFolderCoordinator(
            store: FileWatchFolderStore(rootURL: libraryRoot),
            watcherFactory: watcherFactory,
            digest: ContentHexDigest(),
            policy: policy
        )
        let box = ImportRecorderBox(recorder: recorder)
        coordinator.importExecutor = { url, _ in
            box.recorder.record(url: url)
        }
        let announcementBox = AnnouncementCollectorBox(collector: collector)
        coordinator.announce = { event in
            announcementBox.collector.record(event)
        }
        return (coordinator, recorder, collector)
    }

    /// Box so the Sendable closure can reach the non-Sendable recorder
    /// through an unsafe reference, matching how AppState is captured.
    private struct ImportRecorderBox: @unchecked Sendable {
        let recorder: ImportRecorder
    }

    private struct NoopDirectoryWatcher: DirectoryWatching {
        var didStart: (@Sendable (URL) -> Void)?

        func start(directoryURL: URL, onEvent: @escaping @Sendable () -> Void) -> DirectoryWatchHandle? {
            didStart?(directoryURL)
            return nil
        }
    }

    @discardableResult
    private func writeJSON(_ name: String = "run.json") throws -> URL {
        let url = watchedDir.appendingPathComponent(name)
        try Data("{\"marker\":\"\(name)\"}".utf8).write(to: url)
        return url
    }

    private func waitForCondition(
        timeout: TimeInterval,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: - Folder management

    func testAddFolderPersistsConfiguration() throws {
        let (coordinator, _, _) = makeCoordinator()
        XCTAssertTrue(coordinator.addFolder(url: watchedDir, defaultTagName: "watch"))

        // Persisted snapshot round-trips through the store.
        let snapshot = FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty()
        XCTAssertEqual(snapshot.folders.count, 1)
        XCTAssertEqual(snapshot.folders.first?.displayName, watchedDir.lastPathComponent)
        XCTAssertEqual(snapshot.folders.first?.defaultTagName, "watch")

        coordinator.removeFolder(id: snapshot.folders.first!.id)
        XCTAssertTrue(FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty().folders.isEmpty)
    }

    func testAddFolderBaselinesExistingFilesAndImportsNewOnes() async throws {
        // Adding a folder records what is already there and imports none of
        // it (#179). A file that arrives afterwards is imported by an
        // ordinary pass, without asking for the existing files.
        _ = try writeJSON("existing.json")
        let (coordinator, recorder, _) = makeCoordinator()
        defer { coordinator.shutdown() }

        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        await waitForCondition(timeout: 1.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertTrue(recorder.recordedURLs.isEmpty, "existing files must not be imported on add")

        let fresh = try writeJSON("fresh.json")
        // Pausing and resuming runs an ordinary pass that does not include the baseline.
        coordinator.setAllPaused(true)
        coordinator.setAllPaused(false)
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(
            recorder.recordedURLs.map { $0.resolvingSymlinksInPath() },
            [fresh.resolvingSymlinksInPath()]
        )
    }

    func testBaselinedFileStaysOutAfterRelaunchAndModificationImportsIt() async throws {
        let existing = try writeJSON("existing.json")
        let (first, firstRecorder, _) = makeCoordinator()
        XCTAssertTrue(first.addFolder(url: watchedDir))
        first.shutdown()
        XCTAssertTrue(firstRecorder.recordedURLs.isEmpty)

        // The baseline is persisted before the file changes.
        let saved = try XCTUnwrap(FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty().states.first)
        XCTAssertFalse(saved.baselinePending)
        XCTAssertEqual(saved.baseline.count, 1)
        XCTAssertTrue(saved.baseline.first?.hasSuffix("|existing.json") ?? false)

        // After relaunch an ordinary pass skips the baselined file. A new
        // file imported by that pass shows that the pass ran.
        let (second, recorder, _) = makeCoordinator()
        defer { second.shutdown() }
        second.start()
        let fresh = try writeJSON("fresh.json")
        second.setAllPaused(true)
        second.setAllPaused(false)
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.map(\.lastPathComponent), [fresh.lastPathComponent])

        // Changing the file gives it a new key, so an ordinary pass imports it.
        try Data("{\"marker\":\"changed, longer content\"}".utf8).write(to: existing)
        second.setAllPaused(true)
        second.setAllPaused(false)
        await waitForCondition(timeout: 3.0) { recorder.recordedURLs.count >= 2 }
        XCTAssertEqual(recorder.recordedURLs.map(\.lastPathComponent), ["fresh.json", "existing.json"])
    }

    /// The baseline is the folder's contents when `addFolder` returns. A file
    /// that arrives before the first scan runs is new and imports in an
    /// ordinary pass.
    func testFileArrivingRightAfterAddIsImported() async throws {
        _ = try writeJSON("existing.json")
        let (coordinator, recorder, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        // Written before the add's first scan, which waits about 300 ms.
        let late = try writeJSON("late.json")
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.map(\.lastPathComponent), [late.lastPathComponent])
    }

    /// Every existing file is baselined, however many there are: the
    /// processed-content ledger limit does not cut the baseline.
    func testBaselineKeepsEveryExistingFileBeyondTheLedgerLimit() async throws {
        for name in ["a.json", "b.json", "c.json"] {
            _ = try writeJSON(name)
        }
        let (coordinator, recorder, _) = makeCoordinator(maxLedgerEntries: 1)
        defer { coordinator.shutdown() }
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        XCTAssertEqual(
            FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty().states.first?.baseline.count,
            3
        )

        let fresh = try writeJSON("fresh.json")
        coordinator.setAllPaused(true)
        coordinator.setAllPaused(false)
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        // Give a wrong extra import time to show up before the check.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(recorder.recordedURLs.map(\.lastPathComponent), [fresh.lastPathComponent])
    }

    func testImportExistingNowImportsTheBaselinedFiles() async throws {
        let existing = try writeJSON("existing.json")
        let (coordinator, recorder, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        await waitForCondition(timeout: 1.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertTrue(recorder.recordedURLs.isEmpty)

        coordinator.importExistingNow()
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(
            recorder.recordedURLs.map { $0.resolvingSymlinksInPath() },
            [existing.resolvingSymlinksInPath()]
        )
    }

    // MARK: - Ledgering and dedupe

    func testImportedFileIsLedgeredAndNotReimported() async throws {
        _ = try writeJSON()
        let (coordinator, recorder, _) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.count, 1)

        // Second scan pass: the file is still there but its content hash is
        // ledgered; steady-state duplicates are silent.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.recordedURLs.count, 1, "ledgered file must not reimport")
        XCTAssertEqual(coordinator.recentImports.count, 1)

        // Persisted ledger carries the hash.
        let snapshot = FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty()
        XCTAssertEqual(snapshot.states.first?.ledger.count, 1)
        XCTAssertEqual(snapshot.states.first?.ledger.first?.outcome, .imported)
    }

    func testRenamedDuplicateContentIsSkipped() async throws {
        _ = try writeJSON("run.json")
        let (coordinator, recorder, _) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.count, 1)
        let originalURL = watchedDir.appendingPathComponent("run.json")

        // Same content, new name.
        try FileManager.default.moveItem(at: originalURL, to: watchedDir.appendingPathComponent("renamed.json"))
        coordinator.importExistingNow()
        await waitForCondition(timeout: 3.0) {
            coordinator.recentImports.contains { $0.status == .skippedDuplicate }
        }
        XCTAssertEqual(recorder.recordedURLs.count, 1, "renamed duplicate must not import")
        XCTAssertTrue(coordinator.recentImports.contains { $0.status == .skippedDuplicate })
    }

    func testFailedFileIsLedgeredSoItDoesNotRetryForever() async throws {
        _ = try writeJSON("bad.json")
        let (coordinator, recorder, _) = makeCoordinator(importResults: [.failed("bad file")])
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }

        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.recordedURLs.count, 1, "failed file must not retry")
        XCTAssertEqual(coordinator.recentImports.first?.status, .failed)
        XCTAssertFalse(coordinator.recentImports.first?.failureDetail.isEmpty ?? true)
    }

    // MARK: - FIT review queue

    func testAwaitingReviewQueuesBannerAndNotRequeued() async throws {
        let fitURL = watchedDir.appendingPathComponent("multi.fit")
        try Data(repeating: 0x40, count: 16).write(to: fitURL)
        let (coordinator, recorder, _) = makeCoordinator(importResults: [.awaitingReview])
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(coordinator.recentImports.first?.status, .awaitingReview)
        XCTAssertNotNil(coordinator.pendingReviewBanner)
        XCTAssertEqual(coordinator.pendingReviewBanner?.fileName, "multi.fit")

        // Resolve: ledgered as imported, banner cleared.
        coordinator.resolvePendingReview(fileURL: fitURL, outcome: .imported)
        XCTAssertNil(coordinator.pendingReviewBanner)
        let snapshot = FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty()
        XCTAssertEqual(snapshot.states.first?.pendingReview.isEmpty, true)
        XCTAssertEqual(snapshot.states.first?.ledger.first?.outcome, .imported)

        // Next pass: content ledgered, silent duplicate, no requeue.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.recordedURLs.count, 1, "resolved review must not requeue")
    }

    // MARK: - Pause

    func testMasterPauseAndResumePreserveIndependentFolderChoices() throws {
        let (coordinator, _, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        let secondFolder = tempDir.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        XCTAssertTrue(coordinator.addFolder(url: secondFolder))
        let pausedFolder = try XCTUnwrap(coordinator.folders.first)
        coordinator.setPaused(true, folderID: pausedFolder.id)

        coordinator.setAllPaused(true)
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(coordinator.folders.map(\.isPaused), [true, false])
        coordinator.setAllPaused(false)
        XCTAssertFalse(coordinator.isPaused)
        XCTAssertEqual(coordinator.folders.map(\.isPaused), [true, false])
    }

    func testFolderAddedDuringMasterPauseResumesWithoutChangingItsOwnChoice() async throws {
        let startedWatches = ImportRecorder(results: [])
        let (coordinator, recorder, _) = makeCoordinator(watcherFactory: {
            NoopDirectoryWatcher { _ = startedWatches.record(url: $0) }
        })
        defer { coordinator.shutdown() }
        coordinator.setAllPaused(true)
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        XCTAssertTrue(startedWatches.recordedURLs.isEmpty)
        XCTAssertEqual(coordinator.folders.map(\.isPaused), [false])
        let file = try writeJSON("new-during-pause.json")

        // A historical scan cannot bypass master pause, even for a new folder.
        coordinator.importExistingNow()
        await waitForCondition(timeout: 0.45) { !recorder.recordedURLs.isEmpty }
        XCTAssertTrue(recorder.recordedURLs.isEmpty)

        coordinator.setAllPaused(false)
        coordinator.importExistingNow()
        await waitForCondition(timeout: 2) { recorder.recordedURLs.contains(file) }
        XCTAssertEqual(recorder.recordedURLs.map { $0.resolvingSymlinksInPath() }, [file.resolvingSymlinksInPath()])
        XCTAssertEqual(startedWatches.recordedURLs.count, 1)
    }

    func testMasterPausePersistsWithoutAnExistingFolder() {
        let (first, _, _) = makeCoordinator()
        first.setAllPaused(true)
        first.shutdown()

        let (fresh, _, _) = makeCoordinator()
        defer { fresh.shutdown() }
        fresh.start()
        XCTAssertTrue(fresh.isPaused)
        XCTAssertTrue(fresh.folders.isEmpty)
    }

    func testActiveFolderUsesDefaultTagAtNextImportWithoutRestart() async throws {
        let (coordinator, _, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        var observedTags: [String] = []
        coordinator.importExecutor = { _, configuration in
            observedTags.append(configuration.defaultTagName)
            return .imported
        }
        XCTAssertTrue(coordinator.addFolder(url: watchedDir, defaultTagName: "before"))
        let id = try XCTUnwrap(coordinator.folders.first?.id)
        _ = try writeJSON("first.json")
        coordinator.importExistingNow()
        await waitForCondition(timeout: 2) { observedTags.count == 1 }
        XCTAssertEqual(observedTags, ["before"])

        coordinator.setDefaultTag("after", folderID: id)
        _ = try writeJSON("second-and-different.json")
        coordinator.importExistingNow()
        await waitForCondition(timeout: 2) { observedTags.count == 2 }
        XCTAssertEqual(observedTags, ["before", "after"])
    }

    func testPauseBlocksScansAndImports() async throws {
        _ = try writeJSON()
        let (coordinator, recorder, _) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.count, 1)

        // Pause: a new file must not import.
        let folderID = coordinator.folders.first!.id
        coordinator.setPaused(true, folderID: folderID)
        XCTAssertFalse(coordinator.isPaused)
        XCTAssertFalse(coordinator.canScanFolders)
        _ = try writeJSON("second.json")
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(recorder.recordedURLs.count, 1)
    }

    // MARK: - Resource limits

    func testOversizedFileIsReportedOnceAndNotReRead() async throws {
        // 200 bytes against a 10-byte limit: the scanner proves the oversize by
        // reading limit + 1 and throws the product resource-limit error.
        let bigURL = watchedDir.appendingPathComponent("huge.json")
        try Data(repeating: 0x61, count: 200).write(to: bigURL)
        let (coordinator, recorder, _) = makeCoordinator(maxFileBytes: 10)

        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !coordinator.recentImports.isEmpty }

        XCTAssertEqual(recorder.recordedURLs.count, 0, "oversized file must never reach the importer")
        XCTAssertEqual(coordinator.recentImports.count, 1)
        XCTAssertEqual(coordinator.recentImports.first?.status, .failed)
        XCTAssertEqual(coordinator.recentImports.first?.fileName, "huge.json")
        XCTAssertFalse(coordinator.recentImports.first?.failureDetail.isEmpty ?? true)

        // Further passes must not re-report it, and must not ledger it (there
        // is no hash to ledger), so the panel does not accumulate rows.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(coordinator.recentImports.count, 1, "oversized file must be reported exactly once")
        XCTAssertEqual(recorder.recordedURLs.count, 0)
    }

    func testSetDefaultTagNormalisesAndPersists() throws {
        let (coordinator, _, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        let id = try XCTUnwrap(coordinator.folders.first?.id)
        coordinator.setDefaultTag("\t Garmin \n", folderID: id)
        XCTAssertEqual(coordinator.folders.first?.defaultTagName, "Garmin")
        XCTAssertEqual(FileWatchFolderStore(rootURL: libraryRoot).loadOrEmpty().folders.first?.defaultTagName, "Garmin")
        coordinator.setDefaultTag("   ", folderID: id)
        XCTAssertEqual(coordinator.folders.first?.defaultTagName, "")
    }

    // MARK: - Observed outcomes survive relaunch (#182)

    func testOversizedNoticeIsNotRepeatedAfterRelaunch() async throws {
        let bigURL = watchedDir.appendingPathComponent("huge.json")
        try Data(repeating: 0x61, count: 200).write(to: bigURL)
        let (first, _, _) = makeCoordinator(maxFileBytes: 10)
        XCTAssertTrue(addFolderImportingExisting(first, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !first.recentImports.isEmpty }
        XCTAssertEqual(first.recentImports.count, 1)
        first.shutdown()

        // A small new file is the witness that the relaunch pass ran: it
        // imports in the same pass that classifies the oversized file.
        try Data("{}".utf8).write(to: watchedDir.appendingPathComponent("witness.json"))
        let (second, recorder, announcements) = makeCoordinator(maxFileBytes: 10)
        defer { second.shutdown() }
        second.start()
        second.importExistingNow()
        await waitForCondition(timeout: 3.0) { !announcements.collected.isEmpty }
        XCTAssertEqual(recorder.recordedURLs.map(\.lastPathComponent), ["witness.json"])
        XCTAssertFalse(
            second.recentImports.contains { $0.fileName == "huge.json" },
            "an unchanged oversized file must stay quiet after relaunch"
        )
        // A repeated oversized notice would make the pass announce a failure.
        XCTAssertEqual(announcements.collected, [.watchFolderImportCompleted(count: 1)])
    }

    func testChangedOversizedFileIsEvaluatedAgainAfterRelaunch() async throws {
        let bigURL = watchedDir.appendingPathComponent("huge.json")
        try Data(repeating: 0x61, count: 200).write(to: bigURL)
        let (first, _, _) = makeCoordinator(maxFileBytes: 10)
        XCTAssertTrue(addFolderImportingExisting(first, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !first.recentImports.isEmpty }
        first.shutdown()

        // A new size is a new fingerprint, so the file is judged again.
        try Data(repeating: 0x62, count: 300).write(to: bigURL)
        let (second, _, _) = makeCoordinator(maxFileBytes: 10)
        defer { second.shutdown() }
        second.start()
        second.importExistingNow()
        await waitForCondition(timeout: 3.0) { !second.recentImports.isEmpty }
        XCTAssertEqual(second.recentImports.count, 1)
        XCTAssertEqual(second.recentImports.first?.status, .failed)
    }

    func testDuplicateNoticeIsNotRepeatedAfterRelaunch() async throws {
        _ = try writeJSON("run.json")
        let (first, recorder, _) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(first, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        let original = watchedDir.appendingPathComponent("run.json")
        try Data(contentsOf: original).write(to: watchedDir.appendingPathComponent("copy-of-run.json"))
        first.importExistingNow()
        await waitForCondition(timeout: 3.0) {
            first.recentImports.contains { $0.status == .skippedDuplicate }
        }
        XCTAssertEqual(first.recentImports.filter { $0.status == .skippedDuplicate }.count, 1)
        first.shutdown()

        // A new file is the witness that the relaunch pass ran: it imports in
        // the same pass that classifies the duplicate.
        try writeJSON("witness.json")
        let (second, secondRecorder, announcements) = makeCoordinator()
        defer { second.shutdown() }
        second.start()
        second.importExistingNow()
        await waitForCondition(timeout: 3.0) { !announcements.collected.isEmpty }
        XCTAssertEqual(secondRecorder.recordedURLs.map(\.lastPathComponent), ["witness.json"])
        XCTAssertFalse(
            second.recentImports.contains { $0.status == .skippedDuplicate },
            "a duplicate already reported must stay quiet after relaunch"
        )
        XCTAssertEqual(announcements.collected, [.watchFolderImportCompleted(count: 1)])
    }

    // MARK: - Moved folders (#181)

    func testMovedFolderIsFollowedAndItsLocationAndNameAreUpdated() async throws {
        let (first, _, _) = makeCoordinator()
        XCTAssertTrue(first.addFolder(url: watchedDir))
        let id = try XCTUnwrap(first.folders.first?.id)
        XCTAssertEqual(first.folders.first?.lastKnownPath, watchedDir.resolvingSymlinksInPath().path)
        let oldBookmark = try XCTUnwrap(first.folders.first?.bookmarkData)
        first.shutdown()

        let movedDir = tempDir.appendingPathComponent("watched-moved")
        try FileManager.default.moveItem(at: watchedDir, to: movedDir)
        let (second, recorder, _) = makeCoordinator()
        defer { second.shutdown() }
        second.start()

        let folder = try XCTUnwrap(second.folders.first { $0.id == id })
        XCTAssertEqual(
            folder.lastKnownPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            movedDir.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(folder.displayName, "watched-moved")
        XCTAssertNotEqual(folder.bookmarkData, oldBookmark, "the bookmark follows the folder to its new path")
        XCTAssertFalse(second.unavailableFolderIDs.contains(id))

        // The update is persisted, so a later launch starts from the new location.
        let (third, _, _) = makeCoordinator()
        defer { third.shutdown() }
        third.start()
        XCTAssertEqual(third.folders.first?.displayName, "watched-moved")
        _ = recorder
    }

    /// After a move, availability reports and failure rows use the folder's
    /// new name, not the name it had when it was activated.
    func testMovedFolderReportsUnavailabilityUnderItsNewName() async throws {
        let (first, _, _) = makeCoordinator()
        XCTAssertTrue(first.addFolder(url: watchedDir))
        let id = try XCTUnwrap(first.folders.first?.id)
        first.shutdown()

        let movedDir = tempDir.appendingPathComponent("watched-moved")
        try FileManager.default.moveItem(at: watchedDir, to: movedDir)
        let (second, _, announcements) = makeCoordinator()
        defer { second.shutdown() }
        second.start()
        XCTAssertEqual(second.folders.first?.displayName, "watched-moved")

        try FileManager.default.removeItem(at: movedDir)
        second.importExistingNow()
        await waitForCondition(timeout: 3.0) { second.unavailableFolderIDs.contains(id) }

        XCTAssertEqual(
            second.recentImports.filter { $0.status == .failed && $0.folderID == id }.map(\.folderName),
            ["watched-moved"]
        )
        XCTAssertTrue(announcements.collected.contains(.watchFolderUnavailable(name: "watched-moved")))
        XCTAssertFalse(announcements.collected.contains(.watchFolderUnavailable(name: "watched")))
    }

    func testRenamedDisplayNameSurvivesAMove() async throws {
        let (first, _, _) = makeCoordinator()
        XCTAssertTrue(first.addFolder(url: watchedDir))
        first.shutdown()
        let store = FileWatchFolderStore(rootURL: libraryRoot)
        var snapshot = store.loadOrEmpty()
        snapshot.folders[0].displayName = "Garmin"
        try store.save(snapshot)
        try FileManager.default.moveItem(at: watchedDir, to: tempDir.appendingPathComponent("elsewhere"))

        let (second, _, _) = makeCoordinator()
        defer { second.shutdown() }
        second.start()
        XCTAssertEqual(second.folders.first?.displayName, "Garmin")
        XCTAssertEqual(second.folders.first?.lastKnownPath.map { URL(fileURLWithPath: $0).lastPathComponent }, "elsewhere")
    }

    // MARK: - Folder availability

    func testFolderRemovedWhileWatchingIsReportedOnceAndRecovers() async throws {
        _ = try writeJSON()
        let (coordinator, recorder, _) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        let folderID = try XCTUnwrap(coordinator.folders.first?.id)
        XCTAssertTrue(coordinator.unavailableFolderIDs.isEmpty)

        // Eject equivalent: the watched directory disappears with the app
        // running. This must not read as "watched and empty".
        try FileManager.default.removeItem(at: watchedDir)
        coordinator.importExistingNow()
        await waitForCondition(timeout: 3.0) { coordinator.unavailableFolderIDs.contains(folderID) }

        XCTAssertEqual(coordinator.unavailableFolderIDs, [folderID])
        let failures = coordinator.recentImports.filter {
            $0.status == .failed && $0.folderID == folderID
        }
        XCTAssertEqual(failures.count, 1, "unavailability must be reported once")
        XCTAssertTrue(failures.first?.failureDetail.contains("not available") ?? false)

        // Further passes must not repeat the row.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(
            coordinator.recentImports.filter { $0.status == .failed && $0.folderID == folderID }.count,
            1
        )

        // Remount equivalent: the directory returns and watching resumes
        // without re-adding the folder, picking up a new file.
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        _ = try writeJSON("after-remount.json")
        coordinator.importExistingNow()
        await waitForCondition(timeout: 3.0) { recorder.recordedURLs.count >= 2 }
        XCTAssertTrue(coordinator.unavailableFolderIDs.isEmpty, "recovery must clear the flag")
        XCTAssertEqual(recorder.recordedURLs.count, 2)
    }

    func testPausedFolderIsNeverReportedUnavailable() async throws {
        _ = try writeJSON()
        let (coordinator, recorder, _) = makeCoordinator()
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        let folderID = coordinator.folders.first!.id

        // Pause, then remove the directory: unavailability is expected while
        // paused, so it must not surface as a fault.
        coordinator.setPaused(true, folderID: folderID)
        try FileManager.default.removeItem(at: watchedDir)
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(coordinator.unavailableFolderIDs.isEmpty)
        XCTAssertTrue(coordinator.recentImports.allSatisfy { $0.status != .failed })

        // Resume with the directory restored: watching returns cleanly.
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        coordinator.setPaused(false, folderID: folderID)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(coordinator.unavailableFolderIDs.isEmpty)
    }

    // MARK: - Pending review lifecycle

    func testQueuedReviewBannerIsRestoredOnRelaunch() async throws {
        let fitURL = watchedDir.appendingPathComponent("multi.fit")
        try Data(repeating: 0x40, count: 16).write(to: fitURL)
        let (first, recorder, _) = makeCoordinator(importResults: [.awaitingReview])
        XCTAssertTrue(addFolderImportingExisting(first, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertNotNil(first.pendingReviewBanner)

        // Simulate relaunch: a fresh coordinator over the same persisted store.
        // The queued review is persisted state, so its banner must return
        // without waiting for another FIT file to arrive.
        let (second, _, _) = makeCoordinator()
        second.start()
        XCTAssertNotNil(second.pendingReviewBanner, "queued review must survive relaunch")
        XCTAssertEqual(second.pendingReviewBanner?.fileName, "multi.fit")
        XCTAssertEqual(
            second.pendingReviewBanner?.fileURL.resolvingSymlinksInPath(),
            fitURL.resolvingSymlinksInPath()
        )
    }

    func testRemovingFolderStopsScanningWhileOtherFoldersKeepImporting() async throws {
        let (coordinator, recorder, _) = makeCoordinator()
        defer { coordinator.shutdown() }
        let retainedFolder = tempDir.appendingPathComponent("still-watched")
        try FileManager.default.createDirectory(at: retainedFolder, withIntermediateDirectories: true)
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        XCTAssertTrue(coordinator.addFolder(url: retainedFolder))
        let removedID = try XCTUnwrap(coordinator.folders.first?.id)

        let previousFile = try writeJSON("already-imported.json")
        coordinator.importExistingNow()
        await waitForCondition(timeout: 2) { recorder.recordedURLs.contains(previousFile) }
        XCTAssertEqual(recorder.recordedURLs.map { $0.resolvingSymlinksInPath() }, [previousFile.resolvingSymlinksInPath()])

        coordinator.removeFolder(id: removedID)
        let ignoredFile = try writeJSON("after-removal.json")
        let retainedFile = retainedFolder.appendingPathComponent("continue.json")
        try Data("different fixture".utf8).write(to: retainedFile)
        coordinator.importExistingNow()
        await waitForCondition(timeout: 2) { recorder.recordedURLs.contains(retainedFile) }

        XCTAssertEqual(
            recorder.recordedURLs.map { $0.resolvingSymlinksInPath() },
            [previousFile, retainedFile].map { $0.resolvingSymlinksInPath() }
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: ignoredFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: previousFile.path))
        XCTAssertEqual(coordinator.folders.map(\.displayName), ["still-watched"])
    }

    func testRemovingOneFolderResurfacesAnotherFoldersQueuedReview() async throws {
        let secondDir = tempDir.appendingPathComponent("watched-2")
        try FileManager.default.createDirectory(at: secondDir, withIntermediateDirectories: true)
        let fitA = watchedDir.appendingPathComponent("a.fit")
        let fitB = secondDir.appendingPathComponent("b.fit")
        try Data(repeating: 0x40, count: 16).write(to: fitA)
        try Data(repeating: 0x40, count: 24).write(to: fitB)

        let (coordinator, recorder, _) = makeCoordinator(
            importResults: [.awaitingReview, .awaitingReview]
        )
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: secondDir))
        await waitForCondition(timeout: 3.0) { recorder.recordedURLs.count >= 2 }

        // Both files queued; exactly one banner is on screen.
        XCTAssertNotNil(coordinator.pendingReviewBanner)
        let visibleFolderID = try XCTUnwrap(coordinator.pendingReviewBanner?.folderID)
        XCTAssertEqual(coordinator.folders.count, 2)

        // Removing the folder that owns the visible banner must not strand the
        // other folder's queued review.
        coordinator.removeFolder(id: visibleFolderID)
        XCTAssertNotNil(
            coordinator.pendingReviewBanner,
            "the other folder's queued review must re-surface"
        )
        XCTAssertNotEqual(coordinator.pendingReviewBanner?.folderID, visibleFolderID)

        // Removing the last folder clears the banner entirely.
        let remaining = coordinator.folders.first?.id
        if let remaining {
            coordinator.removeFolder(id: remaining)
        }
        XCTAssertNil(coordinator.pendingReviewBanner)
        XCTAssertTrue(coordinator.folders.isEmpty)
    }

    func testQueuedReviewForVanishedFileIsNotSurfaced() async throws {
        let fitURL = watchedDir.appendingPathComponent("gone.fit")
        try Data(repeating: 0x40, count: 16).write(to: fitURL)
        let (coordinator, recorder, _) = makeCoordinator(importResults: [.awaitingReview])
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        XCTAssertNotNil(coordinator.pendingReviewBanner)

        // The user moved the file away before reviewing: relaunch must not
        // offer a review that cannot be opened.
        try FileManager.default.removeItem(at: fitURL)
        let (relaunched, _, _) = makeCoordinator()
        relaunched.start()
        XCTAssertNil(relaunched.pendingReviewBanner)
    }

    // MARK: - Announcement aggregation

    func testAnnouncesOncePerPassNotPerFile() async throws {
        // Three files land in one pass: a background watcher must make one
        // aggregate announcement, not three.
        _ = try writeJSON("a.json")
        _ = try writeJSON("b.json")
        _ = try writeJSON("c.json")
        let (coordinator, recorder, announcements) = makeCoordinator()
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { recorder.recordedURLs.count >= 3 }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(recorder.recordedURLs.count, 3)
        XCTAssertEqual(
            announcements.collected,
            [.watchFolderImportCompleted(count: 3)],
            "one aggregate announcement per pass, never one per file"
        )

        // Idle passes must stay silent: announcing "nothing happened" every
        // poll is exactly the spam the accessibility policy forbids.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(announcements.collected.count, 1, "idle passes must not announce")
    }

    func testFailureOutranksSuccessInTheAnnouncement() async throws {
        // One good file and one bad file in the same pass: the failure must be
        // spoken, because an error masked by a sibling success is invisible to
        // a screen-reader user.
        _ = try writeJSON("good.json")
        _ = try writeJSON("bad.json")
        let (coordinator, recorder, announcements) = makeCoordinator(
            importResults: [.imported, .failed("bad file")]
        )
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { recorder.recordedURLs.count >= 2 }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(
            announcements.collected,
            [.watchFolderImportFailed(count: 1)]
        )
    }

    func testUnavailabilityIsAnnouncedOncePerEdge() async throws {
        _ = try writeJSON()
        let (coordinator, recorder, announcements) = makeCoordinator()
        XCTAssertTrue(coordinator.addFolder(url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }

        try FileManager.default.removeItem(at: watchedDir)
        coordinator.importExistingNow()
        await waitForCondition(timeout: 3.0) { !coordinator.unavailableFolderIDs.isEmpty }
        try await Task.sleep(for: .milliseconds(300))

        let unavailableEvents = announcements.collected.filter {
            if case .watchFolderUnavailable = $0 { return true }
            return false
        }
        XCTAssertEqual(unavailableEvents.count, 1)
        XCTAssertEqual(
            unavailableEvents.first,
            .watchFolderUnavailable(name: watchedDir.lastPathComponent)
        )

        // Repeated polls while still gone must not repeat the announcement.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(
            announcements.collected.filter {
                if case .watchFolderUnavailable = $0 { return true }
                return false
            }.count,
            1,
            "unavailability is announced per transition, not per poll"
        )
    }

    func testQueuedReviewIsAnnouncedOnce() async throws {
        _ = try writeJSON("multi.fit")
        let (coordinator, recorder, announcements) = makeCoordinator(
            importResults: [.awaitingReview]
        )
        XCTAssertTrue(addFolderImportingExisting(coordinator, url: watchedDir))
        await waitForCondition(timeout: 3.0) { !recorder.recordedURLs.isEmpty }
        try await Task.sleep(for: .milliseconds(300))

        let reviewEvents = announcements.collected.filter {
            if case .watchFolderReviewReady = $0 { return true }
            return false
        }
        XCTAssertEqual(reviewEvents, [.watchFolderReviewReady(name: "multi.fit")])

        // The queued file is not ledgered, so every later pass sees it again;
        // it must not be re-announced on each poll.
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        coordinator.importExistingNow()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(
            announcements.collected.filter {
                if case .watchFolderReviewReady = $0 { return true }
                return false
            }.count,
            1,
            "a queued review is announced once, not per poll"
        )
    }
}
