import Foundation
import RunPlayCore
import RunPlayPlatform

/// What the banner's Review… action found for a queued file.
enum WatchFolderReviewResult: Equatable, Sendable {
    /// The review sheet opened; it resolves the file when it finishes.
    case presented
    /// The file no longer has several sessions, so it imports directly.
    case notNeeded
    /// The file cannot be reviewed; the message is already shown.
    case failed(String)
}

/// The result of one watch-folder import execution, with display detail.
struct WatchFolderExecutionResult: Sendable {
    let outcome: WatchFolderImportOutcome
    let failureDetail: String
    /// Informational detail for an import, shown on its recent-imports row.
    var detail: String? = nil

    static let imported = WatchFolderExecutionResult(outcome: .imported, failureDetail: "")

    static func imported(detail: String?) -> WatchFolderExecutionResult {
        WatchFolderExecutionResult(outcome: .imported, failureDetail: "", detail: detail)
    }
    static let duplicate = WatchFolderExecutionResult(outcome: .skippedDuplicate, failureDetail: "")

    static func failed(_ detail: String) -> WatchFolderExecutionResult {
        WatchFolderExecutionResult(outcome: .failed, failureDetail: detail)
    }

    static let awaitingReview = WatchFolderExecutionResult(outcome: .awaitingReview, failureDetail: "")

    /// True when the import's task was cancelled before the file was
    /// imported. That is no outcome of the file: the coordinator records and
    /// ledgers nothing, so a later pass takes the file again.
    var wasCancelled = false

    static let cancelled = WatchFolderExecutionResult(outcome: .failed, failureDetail: "", wasCancelled: true)
}

/// Orchestrates watch-folder scanning, settling, dedupe, and import hand-off.
///
/// Design rules (mirroring the `AppSessionController` task-ownership
/// precedent):
///
/// - The periodic poll is the **authoritative** detector; DispatchSource
///   events only wake it early. Missed events degrade to poll latency.
/// - Hashing and directory listing run detached from the main actor;
///   published state mutates only on the main actor.
/// - Import execution is delegated to `AppState` so the existing pipeline
///   (training-load restamp, persistence, library refresh, tags) is reused;
///   the coordinator never duplicates import logic.
/// - A file is ledgered exactly once per outcome, including failures, so a
///   bad file never retries forever. Files awaiting FIT review are queued,
///   not ledgered, until the review resolves.
/// - Steady-state duplicates (content ledgered long ago, file still in the
///   folder) are silent: the recent-imports panel records events, not
///   directory inventory.
@MainActor
final class WatchFolderCoordinator: ObservableObject {

    // MARK: - Published state

    /// Bounded recent-import rows, newest first.
    @Published private(set) var recentImports: [WatchFolderImportRecord] = []

    /// Configured folders as persisted.
    @Published private(set) var folders: [WatchFolderConfiguration] = []

    /// Master pause: when true no folder is scanned or imported.
    @Published private(set) var isPaused = false

    var canScanFolders: Bool {
        folders.contains { !isEffectivelyPaused($0) }
    }

    func isEffectivelyPaused(_ folder: WatchFolderConfiguration) -> Bool {
        isPaused || folder.isPaused
    }

    /// The queued FIT file surfaced by the non-modal banner, if any.
    @Published private(set) var pendingReviewBanner: PendingReviewBanner?

    /// Folders that were watchable but whose directory is currently gone
    /// (volume ejected, folder deleted or moved, permission revoked). The
    /// settings pane shows these as **Unavailable** rather than silently
    /// listing them as watching; watching resumes automatically when the
    /// directory returns.
    @Published private(set) var unavailableFolderIDs: Set<UUID> = []

    struct PendingReviewBanner: Equatable, Sendable {
        /// Folder that owns the queued file, so removing that folder can drop
        /// exactly this banner.
        let folderID: UUID
        let folderName: String
        let fileName: String
        let fileURL: URL
    }

    // MARK: - Collaborators (injected)

    private let store: FileWatchFolderStore
    private let bookmarkStore: SecurityScopedBookmarkStore
    private let watcherFactory: () -> any DirectoryWatching
    private let policy: WatchFolderScanPolicy
    private let scanner: WatchFolderScanner

    /// Executes one import through the existing AppState pipeline.
    /// Returns the outcome; the coordinator owns ledgering either way.
    var importExecutor: ((URL, WatchFolderConfiguration) async -> WatchFolderExecutionResult)?
    /// Presents the multi-session FIT review sheet for a queued file
    /// (user-initiated from the banner) and reports what it found.
    var reviewPresenter: ((URL) async -> WatchFolderReviewResult)?
    /// Whether AppState can accept a background import right now (no manual
    /// import/scan/sheet in flight). When false the file stays a candidate.
    var canImportNow: () -> Bool = { true }

    /// Announcement sink. Injected by `AppState` so watch-folder outcomes are
    /// spoken. Announcing is aggregated **once per scan pass**, never per file
    /// and never per poll when nothing changed: a background watcher that spoke
    /// for every row would be exactly the announcement spam the accessibility
    /// policy forbids. Nil in tests that do not assert speech.
    var announce: ((AccessibilityAnnouncementEvent) -> Void)?

    // MARK: - Runtime state

    private struct ActiveFolder {
        /// Kept equal to the entry in `folders` by `updateFolder`, so a moved
        /// folder's new name reaches availability reports and import records.
        var configuration: WatchFolderConfiguration
        let resolvedURL: URL
        let scopedAccess: SecurityScopedBookmarkStore.ScopedAccess?
        let watchHandle: (any DirectoryWatchHandle)?
    }

    /// Sendable snapshot handed to the detached scan task.
    private struct FolderScanInput: Hashable, Sendable {
        let folderID: UUID
        let displayName: String
        let resolvedURL: URL
    }

    /// Settled-file scan output for one folder (Sendable tuple stand-in).
    private struct FolderScanOutput: Sendable {
        let input: FolderScanInput
        let settledFiles: [WatchFolderScanner.DiscoveredFile]
        /// Every eligible file in the folder this pass, settled or not.
        let allFiles: [WatchFolderScanner.DiscoveredFile]
        /// False when the directory could not be listed at all this pass
        /// (volume ejected, folder deleted or moved, permission revoked).
        /// Distinguishes "gone" from "empty", which zero files alone cannot.
        let isListable: Bool
    }

    /// Result of one detached scan: settled files plus tracker snapshots.
    private struct ScanPassResult: Sendable {
        let outputs: [FolderScanOutput]
        let trackers: [TrackerSnapshot]
    }

    /// Settle-tracker snapshot that crosses into the detached scan and back.
    private struct TrackerSnapshot: Sendable {
        let folderID: UUID
        let tracker: WatchFolderScanner.SettleTracker
    }

    /// Result of the detached hashing step: successful content hashes plus the
    /// files that definitively exceeded a product resource limit.
    private struct HashOutcome: Sendable {
        let hashes: [URL: String]
        let oversized: [(url: URL, detail: String)]
    }

    /// Outcome counts for one scan pass, used to announce **once** per pass.
    struct PassTally: Equatable {
        var imported = 0
        var failed = 0
        var awaitingReview = 0

        var isEmpty: Bool {
            imported == 0 && failed == 0 && awaitingReview == 0
        }
    }

    private var activeFolders: [UUID: ActiveFolder] = [:]

    /// The queued file whose Review… action is running, from the click until
    /// its sheet opens or its direct import ends. The window takes input
    /// again once the scan ends, so a second click must not import it twice.
    private var reviewInProgressURL: URL?
    private var folderStates: [UUID: WatchFolderState] = [:]
    private var settleTrackers: [UUID: WatchFolderScanner.SettleTracker] = [:]
    /// Fingerprints ("size|mtime|path") already classified as ledgered
    /// duplicates, so steady-state polls skip re-hashing unchanged files.
    private var knownDuplicateFingerprints: [UUID: Set<String>] = [:]
    private var pollTask: Task<Void, Never>?
    private var earlyScanPending = false

    // MARK: - Init

    init(
        store: FileWatchFolderStore,
        bookmarkStore: SecurityScopedBookmarkStore = SecurityScopedBookmarkStore(),
        watcherFactory: @escaping () -> any DirectoryWatching = { DispatchSourceDirectoryWatcher() },
        digest: any ContentDigesting,
        policy: WatchFolderScanPolicy = .default
    ) {
        self.store = store
        self.bookmarkStore = bookmarkStore
        self.watcherFactory = watcherFactory
        self.policy = policy
        self.scanner = WatchFolderScanner(digest: digest, policy: policy)
    }

    deinit {
        pollTask?.cancel()
        for (_, folder) in activeFolders {
            folder.watchHandle?.cancel()
            folder.scopedAccess?.stop()
        }
    }

    // MARK: - Lifecycle

    /// Load persisted configuration and begin watching.
    func start() {
        loadFromStore()
        // A review queued before quit is still queued: the pending-review state
        // persists, so restore its banner rather than leaving the file silently
        // invisible until the next new FIT file arrives.
        if pendingReviewBanner == nil {
            surfaceNextPendingReview()
        }
        guard !folders.isEmpty else { return }
        for folder in folders where !isEffectivelyPaused(folder) {
            activate(folder)
        }
        beginPolling()
    }

    func shutdown() {
        pollTask?.cancel()
        pollTask = nil
        for (_, folder) in activeFolders {
            folder.watchHandle?.cancel()
            folder.scopedAccess?.stop()
        }
        activeFolders.removeAll()
    }

    private func loadFromStore() {
        let snapshot = store.loadOrEmpty()
        folders = snapshot.folders
        for state in snapshot.states {
            folderStates[state.folderID] = state
        }
        isPaused = snapshot.masterPaused
    }

    private func beginPolling() {
        guard pollTask == nil else { return }
        pollTask = Task(name: "pollWatchFolders") { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.scanPass()
                let interval = self.policy.pollInterval
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private func activate(_ configuration: WatchFolderConfiguration) {
        guard !isEffectivelyPaused(configuration), activeFolders[configuration.id] == nil else { return }
        do {
            let resolved = try bookmarkStore.resolve(configuration.bookmarkData)
            let access = bookmarkStore.beginAccess(to: resolved.url)
            let watch = watcherFactory().start(directoryURL: resolved.url) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.requestEarlyScan()
                }
            }
            activeFolders[configuration.id] = ActiveFolder(
                configuration: configuration,
                resolvedURL: resolved.url,
                scopedAccess: access,
                watchHandle: watch
            )
            recordResolvedLocation(for: configuration, resolved: resolved)
            // Recovery is a folder-state change, not a file result, so it is
            // reported by the settings pane clearing its Unavailable badge
            // rather than by a Recent Imports row (which would falsely imply a
            // workout was imported).
            unavailableFolderIDs.remove(configuration.id)
        } catch {
            // Never active, so the poll loop cannot report this folder. Mark it
            // unavailable here (once) and let `retryInactiveFolders` recover it
            // automatically when the bookmark resolves again.
            if unavailableFolderIDs.insert(configuration.id).inserted {
                appendRecent(WatchFolderImportRecord(
                    folderID: configuration.id,
                    folderName: configuration.displayName,
                    fileURL: URL(fileURLWithPath: "/"),
                    fileName: configuration.displayName,
                    status: .failed,
                    processedAt: Date(),
                    failureDetail: studioLocalized("This watched folder could not be opened. It may have been moved, renamed, or unmounted. RunPlay Studio will retry automatically; if it stays unavailable, remove it in Watch Folder settings and add it again.")
                ))
            }
        }
    }

    /// Retry folders that are configured and unpaused but not active.
    ///
    /// Covers the launch case where a bookmark could not be resolved because
    /// the volume was not mounted yet: without this a folder added while its
    /// volume is offline would stay dead until the app restarts.
    private func retryInactiveFolders() {
        for configuration in folders
        where !isEffectivelyPaused(configuration) && activeFolders[configuration.id] == nil {
            activate(configuration)
        }
    }

    /// A folder the user moved is followed to its new location, as documented.
    /// Record the new path, rename the row when it still carried the old
    /// folder name, and refresh the bookmark when it went stale or the path
    /// changed, so Settings shows where the folder is now.
    private func recordResolvedLocation(
        for configuration: WatchFolderConfiguration,
        resolved: SecurityScopedBookmarkStore.ResolvedFolder
    ) {
        let newPath = resolved.url.resolvingSymlinksInPath().path
        let moved = configuration.lastKnownPath.map { $0 != newPath } ?? false
        if resolved.wasStale || moved {
            persistStaleBookmarkRefresh(for: configuration, resolved: resolved)
        }
        guard configuration.lastKnownPath != newPath else { return }
        let oldName = configuration.lastKnownPath.map { URL(fileURLWithPath: $0).lastPathComponent }
        updateFolder(id: configuration.id) {
            if oldName == $0.displayName { $0.displayName = URL(fileURLWithPath: newPath).lastPathComponent }
            $0.lastKnownPath = newPath
        }
        persist()
    }

    private func persistStaleBookmarkRefresh(
        for configuration: WatchFolderConfiguration,
        resolved: SecurityScopedBookmarkStore.ResolvedFolder
    ) {
        guard let freshData = try? bookmarkStore.createBookmark(for: resolved.url) else {
            return
        }
        updateFolder(id: configuration.id) { $0.bookmarkData = freshData }
        persist()
    }

    // MARK: - Folder management (settings pane)

    /// Add a user-chosen folder. Returns false when the bookmark could not
    /// be created.
    @discardableResult
    func addFolder(url: URL, defaultTagName: String = "") -> Bool {
        guard let bookmarkData = try? bookmarkStore.createBookmark(for: url) else {
            return false
        }
        let configuration = WatchFolderConfiguration(
            displayName: url.lastPathComponent,
            bookmarkData: bookmarkData,
            defaultTagName: defaultTagName,
            lastKnownPath: url.resolvingSymlinksInPath().path
        )
        folders.append(configuration)
        // Files already in the folder are baselined, not imported (#179).
        // Import Existing Files Now imports them. The baseline is the listing
        // taken here, before this call returns, so a file that arrives after
        // the folder was added is new and imports in an ordinary pass. The
        // listing is one non-recursive directory read. Only when the folder
        // cannot be listed now does its first scan record the baseline.
        var state = WatchFolderState(folderID: configuration.id, baselinePending: true)
        if scanner.isDirectoryListable(url) {
            state.baseline = Self.baselineKeys(scanner.eligibleFiles(in: url).files)
            state.baselinePending = false
        }
        folderStates[configuration.id] = state
        persist()
        activate(configuration)
        if pollTask == nil {
            beginPolling()
        }
        // Scan once now: a file that arrived since the listing imports at once.
        requestEarlyScan(bypassSettle: true)
        return true
    }

    func removeFolder(id: UUID) {
        if let active = activeFolders.removeValue(forKey: id) {
            active.watchHandle?.cancel()
            active.scopedAccess?.stop()
        }
        folderStates.removeValue(forKey: id)
        settleTrackers.removeValue(forKey: id)
        knownDuplicateFingerprints.removeValue(forKey: id)
        unavailableFolderIDs.remove(id)
        folders.removeAll { $0.id == id }
        // Drop this folder's banner. Any other folder still holding a queued
        // review re-raises its own on the next pass, so removing a folder can
        // never strand another folder's banner or leave one pointing at a
        // folder that no longer exists.
        if pendingReviewBanner?.folderID == id {
            pendingReviewBanner = nil
            surfaceNextPendingReview()
        }
        persist()
    }

    /// Re-raise the banner for any remaining queued review, newest queue first.
    ///
    /// Called after a review resolves or its folder is removed so a queued
    /// file is never silently forgotten: `pendingReview` persists per folder,
    /// so state survives relaunch even when no banner is on screen.
    private func surfaceNextPendingReview() {
        // Newest queue first, deterministic by queue time. Entries whose file
        // vanished are pruned rather than surfaced, so the banner always offers
        // a review the user can actually open.
        var candidates: [(folderID: UUID, folderName: String, entry: WatchFolderPendingReviewEntry)] = []
        var vanished: [(folderID: UUID, key: String)] = []
        for (folderID, state) in folderStates {
            guard let folder = folders.first(where: { $0.id == folderID }),
                  !isEffectivelyPaused(folder) else { continue }
            for (key, entry) in state.pendingReview {
                if FileManager.default.fileExists(atPath: entry.filePath) {
                    candidates.append((folderID, folder.displayName, entry))
                } else {
                    vanished.append((folderID, key))
                }
            }
        }
        if !vanished.isEmpty {
            for item in vanished {
                folderStates[item.folderID]?.pendingReview.removeValue(forKey: item.key)
            }
            persist()
        }
        guard let found = candidates.max(by: { $0.entry.queuedAt < $1.entry.queuedAt }) else {
            return
        }
        pendingReviewBanner = PendingReviewBanner(
            folderID: found.folderID,
            folderName: found.folderName,
            fileName: found.entry.fileName,
            fileURL: URL(fileURLWithPath: found.entry.filePath)
        )
    }

    func setPaused(_ paused: Bool, folderID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }),
              folders[index].isPaused != paused
        else { return }
        folders[index].isPaused = paused
        let folder = folders[index]
        if isEffectivelyPaused(folder) {
            deactivate(folderID: folderID)
            withdrawPendingReviewBanner(ofPausedFolder: folderID)
        } else {
            activate(folder)
            requestEarlyScan(bypassSettle: true)
            if pendingReviewBanner == nil {
                surfaceNextPendingReview()
            }
        }
        persist()
    }

    /// Master pause controls watcher lifetimes without editing folder choices.
    func setAllPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            for folder in folders {
                deactivate(folderID: folder.id)
            }
            pendingReviewBanner = nil
        } else {
            for folder in folders where !folder.isPaused {
                activate(folder)
            }
            if canScanFolders {
                requestEarlyScan(bypassSettle: true)
            }
            if pendingReviewBanner == nil {
                surfaceNextPendingReview()
            }
        }
        persist()
    }

    /// A paused folder offers no review: its file stays queued, and another
    /// folder's queued file takes the banner. Unpausing the folder lets its
    /// file surface again.
    private func withdrawPendingReviewBanner(ofPausedFolder folderID: UUID) {
        guard pendingReviewBanner?.folderID == folderID else { return }
        pendingReviewBanner = nil
        surfaceNextPendingReview()
    }

    private func deactivate(folderID: UUID) {
        if let active = activeFolders.removeValue(forKey: folderID) {
            active.watchHandle?.cancel()
            active.scopedAccess?.stop()
        }
        // Pausing deliberately stops access, so a missing directory is not a fault here.
        unavailableFolderIDs.remove(folderID)
    }

    func setDefaultTag(_ tagName: String, folderID: UUID) {
        updateFolder(id: folderID) { $0.defaultTagName = WatchFolderConfiguration.normalizedTagName(tagName) }
        persist()
    }

    /// "Import existing files now": scan immediately, bypassing the settle
    /// tracker's two-probe requirement — pre-existing files are
    /// definitionally not mid-write. This is the one action that imports the
    /// files a folder already held when it was added (#179).
    func importExistingNow() {
        guard canScanFolders else { return }
        requestEarlyScan(bypassSettle: true, includeBaseline: true)
    }

    /// User-initiated review of the banner's queued FIT file. The file's
    /// content hash is taken first, so the outcome is ledgered only for the
    /// content that was reviewed.
    func presentPendingReview() {
        guard reviewInProgressURL == nil,
              let banner = pendingReviewBanner,
              let reviewPresenter,
              let folder = folders.first(where: { $0.id == banner.folderID }),
              !isEffectivelyPaused(folder)
        else { return }
        reviewInProgressURL = banner.fileURL
        let reviewedHash = (try? scanner.contentHash(for: banner.fileURL)).flatMap { $0.isEmpty ? nil : $0 }
        Task(name: "reviewQueuedFile") { [weak self] in
            let result = await reviewPresenter(banner.fileURL)
            await self?.finishReview(of: banner, reviewedHash: reviewedHash, result: result)
            self?.reviewInProgressURL = nil
        }
    }

    /// A queued file whose review cannot open leaves the queue with a
    /// visible outcome. An unreadable file is ledgered as failed under the
    /// current decoder version, so a later decoder retries it; a file that
    /// now has one session imports the way a watch folder imports any file,
    /// with the same admission checks and announcement. An import that the
    /// coordinator cannot admit now leaves the file queued.
    private func finishReview(
        of banner: PendingReviewBanner,
        reviewedHash: String?,
        result: WatchFolderReviewResult
    ) async {
        // A folder removed while the review ran takes its rows with it.
        guard folders.contains(where: { $0.id == banner.folderID }) else { return }
        let execution: WatchFolderExecutionResult
        switch result {
        case .presented:
            return
        case .failed(let message):
            execution = .failed(message)
        case .notNeeded:
            guard let configuration = folders.first(where: { $0.id == banner.folderID }),
                  !isEffectivelyPaused(configuration),
                  activeFolders[banner.folderID] != nil,
                  canImportNow(),
                  let importExecutor
            else { return }
            execution = await importExecutor(banner.fileURL, configuration)
            guard !execution.wasCancelled, execution.outcome != .awaitingReview else { return }
            var tally = PassTally()
            switch execution.outcome {
            case .imported: tally.imported = 1
            case .failed: tally.failed = 1
            case .skippedDuplicate, .awaitingReview: break
            }
            announcePassResults(tally: tally, newlyUnavailable: [], reviewName: nil)
        }
        appendRecent(WatchFolderImportRecord(
            folderID: banner.folderID,
            folderName: banner.folderName,
            fileURL: banner.fileURL,
            fileName: banner.fileName,
            status: Self.status(for: execution.outcome),
            processedAt: Date(),
            failureDetail: execution.failureDetail,
            detail: execution.detail
        ))
        resolvePendingReview(fileURL: banner.fileURL, outcome: execution.outcome, reviewedHash: .some(reviewedHash))
    }

    /// Dismiss the banner without reviewing; the file stays queued and the
    /// banner returns on the next queued file.
    func dismissPendingReviewBanner() {
        pendingReviewBanner = nil
    }

    // MARK: - Scan scheduling

    /// Event-driven wake: run one scan pass soon, coalesced so a burst of
    /// filesystem events collapses into one pass.
    private func requestEarlyScan(bypassSettle: Bool = false, includeBaseline: Bool = false) {
        if includeBaseline {
            pendingIncludeBaseline = true
        }
        guard !earlyScanPending else {
            if bypassSettle {
                // A user-initiated scan must not be swallowed by a pending
                // coalesced wake; flag it for that pass.
                pendingBypassSettle = true
            }
            return
        }
        earlyScanPending = true
        if bypassSettle {
            pendingBypassSettle = true
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            self.earlyScanPending = false
            let bypass = self.pendingBypassSettle
            let includeBaseline = self.pendingIncludeBaseline
            self.pendingBypassSettle = false
            self.pendingIncludeBaseline = false
            await self.scanPass(bypassSettle: bypass, includeBaseline: includeBaseline)
        }
    }

    private var pendingBypassSettle = false
    private var pendingIncludeBaseline = false

    // MARK: - Scan pass

    /// One authoritative scan across all active folders.
    private func scanPass(bypassSettle: Bool = false, includeBaseline: Bool = false) async {
        guard !isPaused else { return }
        // A folder whose volume was offline at launch never activated; retrying
        // each pass lets it come back without restarting the app.
        retryInactiveFolders()
        guard !activeFolders.isEmpty else { return }

        let inputs = activeFolders.values.map { folder in
            FolderScanInput(
                folderID: folder.configuration.id,
                displayName: folder.configuration.displayName,
                resolvedURL: folder.resolvedURL
            )
        }
        let scanner = self.scanner
        let settleInterval = policy.settleInterval

        // Detached: directory listing, settle probing, and bounded reads.
        // The tracker snapshot crosses the boundary by value and returns
        // for the next pass; probing is pure and deterministic.
        let trackerSnapshots = settleTrackers.map { TrackerSnapshot(folderID: $0.key, tracker: $0.value) }
        let scanned: ScanPassResult = await Task.detached(name: "scanWatchFolders", priority: .utility) {
            Self.scanFolders(
                inputs, trackerSnapshots: trackerSnapshots, scanner: scanner,
                settleInterval: settleInterval, bypassSettle: bypassSettle
            )
        }.value
        // Persist returned trackers only for folders still active; a folder
        // removed mid-pass must not resurrect its tracker.
        let activeIDs = Set(activeFolders.keys)
        for snapshot in scanned.trackers where activeIDs.contains(snapshot.folderID) {
            settleTrackers[snapshot.folderID] = snapshot.tracker
        }

        // One aggregate announcement per pass across every folder: a background
        // watcher must never speak per file or per idle poll.
        var passTally = PassTally()
        var newlyUnavailable: [String] = []

        for output in scanned.outputs {
            guard let active = activeFolders[output.input.folderID] else { continue }
            if handleAvailabilityChange(output, folder: active) {
                newlyUnavailable.append(active.configuration.displayName)
            }
            guard output.isListable else { continue }
            let id = output.input.folderID
            if folderStates[id]?.baselinePending == true, !includeBaseline {
                recordBaseline(output.allFiles, folderID: id)
                continue
            }
            let files = settledFilesOutsideBaseline(output, includeBaseline: includeBaseline)
            let tally = await processSettledFiles(files, in: active)
            passTally.imported += tally.imported
            passTally.failed += tally.failed
            passTally.awaitingReview += tally.awaitingReview
        }

        announcePassResults(
            tally: passTally,
            newlyUnavailable: newlyUnavailable,
            reviewName: pendingReviewBanner?.fileName
        )
    }

    /// Lists every folder, probes each file's settle state and returns the
    /// settled files with the updated trackers. Runs detached: the trackers
    /// cross in and back by value, and probing is pure and deterministic.
    nonisolated private static func scanFolders(
        _ inputs: [FolderScanInput],
        trackerSnapshots: [TrackerSnapshot],
        scanner: WatchFolderScanner,
        settleInterval: TimeInterval,
        bypassSettle: Bool
    ) -> ScanPassResult {
        var trackers: [UUID: WatchFolderScanner.SettleTracker] = [:]
        for snapshot in trackerSnapshots {
            trackers[snapshot.folderID] = snapshot.tracker
        }
        var results: [FolderScanOutput] = []
        for input in inputs {
            // Listability is checked first: an unreadable directory returns
            // zero files, which must not read as "watched and empty".
            let isListable = scanner.isDirectoryListable(input.resolvedURL)
            var files: [WatchFolderScanner.DiscoveredFile] = []
            if isListable {
                files = scanner.eligibleFiles(in: input.resolvedURL).files
            }
            var tracker = trackers[input.folderID]
                ?? WatchFolderScanner.SettleTracker(settleInterval: settleInterval)
            var settled: [WatchFolderScanner.DiscoveredFile] = []
            let now = Date()
            for file in files {
                let key = file.url.absoluteString
                let isSettled = bypassSettle
                    || tracker.update(
                        key: key,
                        byteSize: file.byteSize,
                        contentModificationDate: file.contentModificationDate,
                        now: now
                    )
                if isSettled {
                    settled.append(file)
                }
            }
            tracker.prune(keeping: Set(files.map { $0.url.absoluteString }))
            trackers[input.folderID] = tracker
            results.append(FolderScanOutput(
                input: input,
                settledFiles: settled,
                allFiles: files,
                isListable: isListable
            ))
        }
        return ScanPassResult(
            outputs: results,
            trackers: trackers.map { TrackerSnapshot(folderID: $0.key, tracker: $0.value) }
        )
    }

    /// Key of a file for the baseline. The folder path is left out so moving
    /// the folder does not turn its baselined files into new ones.
    private static func baselineKey(_ file: WatchFolderScanner.DiscoveredFile) -> String {
        "\(file.byteSize)|\(Int(file.contentModificationDate.timeIntervalSince1970 * 1000))|\(file.url.lastPathComponent)"
    }

    /// Baseline keys for every eligible file listed. The baseline is never
    /// cut to a fixed count: a file left out of it would import in an
    /// ordinary pass, against #179. Its size is bounded by the folder's own
    /// listing, which every pass already holds in memory, and each pass drops
    /// the keys of files that are gone, so it only shrinks.
    private static func baselineKeys(_ files: [WatchFolderScanner.DiscoveredFile]) -> [String] {
        files.map(baselineKey)
    }

    /// First scan of a folder that could not be listed when it was added:
    /// remember what is there now.
    private func recordBaseline(_ files: [WatchFolderScanner.DiscoveredFile], folderID: UUID) {
        var state = folderStates[folderID] ?? WatchFolderState(folderID: folderID)
        state.baseline = Self.baselineKeys(files)
        state.baselinePending = false
        folderStates[folderID] = state
        persist()
    }

    /// Settled files that are not part of the baseline. An explicit import of
    /// existing files drops the baseline so its files are imported once; a
    /// pass that did not ask for them also forgets baselined files that are gone.
    private func settledFilesOutsideBaseline(
        _ output: FolderScanOutput,
        includeBaseline: Bool
    ) -> [WatchFolderScanner.DiscoveredFile] {
        let id = output.input.folderID
        guard var state = folderStates[id] else { return output.settledFiles }
        if state.baselinePending {
            state.baselinePending = false
        }
        if includeBaseline {
            guard !state.baseline.isEmpty else {
                folderStates[id] = state
                persist()
                return output.settledFiles
            }
            state.baseline = []
            folderStates[id] = state
            persist()
            return output.settledFiles
        }
        guard !state.baseline.isEmpty else { return output.settledFiles }
        let present = Set(output.allFiles.map(Self.baselineKey))
        let kept = state.baseline.filter { present.contains($0) }
        if kept.count != state.baseline.count {
            state.baseline = kept
            folderStates[id] = state
            persist()
        }
        let baseline = Set(kept)
        return output.settledFiles.filter { !baseline.contains(Self.baselineKey($0)) }
    }

    /// Speak at most a few concise messages per pass.
    ///
    /// A failure outranks a success so an error is never masked by a sibling
    /// import; unavailability and a queued review are spoken because both
    /// otherwise have no non-visual signal at all.
    private func announcePassResults(
        tally: PassTally,
        newlyUnavailable: [String],
        reviewName: String?
    ) {
        guard let announce else { return }
        if tally.failed > 0 {
            announce(.watchFolderImportFailed(count: tally.failed))
        } else if tally.imported > 0 {
            announce(.watchFolderImportCompleted(count: tally.imported))
        }
        for name in newlyUnavailable {
            announce(.watchFolderUnavailable(name: name))
        }
        if tally.awaitingReview > 0, let reviewName {
            announce(.watchFolderReviewReady(name: reviewName))
        }
    }

    /// Report the available ⇄ unavailable transition exactly once per edge.
    ///
    /// An ejected volume or deleted folder must not be silent: without this the
    /// scan returns zero files and the folder looks merely empty, so the user
    /// gets no reason their imports stopped. Equally it must not repeat on
    /// every ~5 s poll, so the row is appended only when the edge is crossed.
    ///
    /// Returns true when this call crossed into unavailable, so the caller can
    /// announce the edge once.
    @discardableResult
    private func handleAvailabilityChange(
        _ output: FolderScanOutput,
        folder: ActiveFolder
    ) -> Bool {
        let id = output.input.folderID
        if !output.isListable {
            guard !unavailableFolderIDs.contains(id) else { return false }
            unavailableFolderIDs.insert(id)
            appendRecent(WatchFolderImportRecord(
                folderID: id,
                folderName: folder.configuration.displayName,
                fileURL: folder.resolvedURL,
                fileName: folder.configuration.displayName,
                status: .failed,
                processedAt: Date(),
                failureDetail: studioLocalized("This watched folder is not available. It may have been ejected, moved, renamed, or deleted. RunPlay Studio will resume watching automatically if it returns.")
            ))
            return true
        } else if unavailableFolderIDs.contains(id) {
            unavailableFolderIDs.remove(id)
        }
        return false
    }

    /// Hash, classify, and import one folder's settled files.
    ///
    /// Returns the outcome counts for this folder's pass so the caller can
    /// announce once per pass rather than once per file.
    @discardableResult
    /// Content hashes of the files that can be read now, and the files that
    /// exceed an import limit. A nil hash means unreadable right now
    /// (vanished, locked); the file is left for the next pass.
    nonisolated private static func hashOutcome(
        for hashable: [WatchFolderScanner.DiscoveredFile], scanner: WatchFolderScanner
    ) -> HashOutcome {
        var ok: [URL: String] = [:]
        var tooLarge: [(url: URL, detail: String)] = []
        for file in hashable {
            do {
                // A nil hash means unreadable right now (vanished,
                // locked); leave it for the next pass rather than
                // failing it.
                if let hash = try scanner.contentHash(for: file.url) {
                    ok[file.url] = hash
                }
            } catch let error as WorkoutResourceLimitError {
                // Definitive: this file can never import. Report it
                // once and stop re-reading it on every pass. Reuses
                // the shared product wording rather than a second
                // copy of the limit.
                tooLarge.append((
                    file.url,
                    error.errorDescription ?? studioLocalized("This file exceeds a RunPlay Studio import limit.")
                ))
            } catch {
                continue
            }
        }
        return HashOutcome(hashes: ok, oversized: tooLarge)
    }

    /// Records each oversized file not yet known by fingerprint as a failure,
    /// once, and as an observed outcome so a relaunch stays quiet about it.
    /// Returns how many it recorded and whether an observed outcome changed;
    /// the caller saves the store once for the whole pass.
    private func recordOversized(
        _ oversized: [(url: URL, detail: String)],
        among files: [WatchFolderScanner.DiscoveredFile],
        in folder: ActiveFolder,
        duplicateFingerprints: inout Set<String>
    ) -> (failed: Int, observedChanged: Bool) {
        let folderID = folder.configuration.id
        var failed = 0
        for entry in oversized {
            guard let file = files.first(where: { $0.url == entry.url }) else { continue }
            let fingerprint = Self.fingerprint(file)
            guard !duplicateFingerprints.contains(fingerprint) else { continue }
            duplicateFingerprints.insert(fingerprint)
            recordObserved(
                WatchFolderObservedOutcome(kind: .oversized, key: fingerprint, fileName: entry.url.lastPathComponent),
                folderID: folderID
            )
            appendRecent(WatchFolderImportRecord(
                folderID: folder.configuration.id,
                folderName: folder.configuration.displayName,
                fileURL: entry.url,
                fileName: entry.url.lastPathComponent,
                status: .failed,
                processedAt: Date(),
                failureDetail: entry.detail
            ))
            failed += 1
        }
        return (failed, failed > 0)
    }

    /// Ledgered content whose file is unchanged needs no new record and
    /// no re-hash next pass: remember the fingerprint. A skip row is
    /// recorded only for a *newly seen* duplicate under a different name
    /// (a rename or copy) — the unchanged original stays silent so every
    /// successful import does not produce a second row. A duplicate already
    /// reported before a relaunch stays quiet. Returns whether an observed
    /// outcome changed; the caller saves the store once for the whole pass.
    private func recordRenamedDuplicates(
        _ duplicates: [WatchFolderScanner.DiscoveredFile],
        hashes: [URL: String],
        state: WatchFolderState,
        in folder: ActiveFolder,
        duplicateFingerprints: inout Set<String>
    ) -> Bool {
        let folderID = folder.configuration.id
        var observedChanged = false
        let ledgerByHash = Dictionary(state.ledger.map { ($0.contentSHA256, $0) }, uniquingKeysWith: { first, _ in first })
        for duplicate in duplicates {
            let fingerprint = Self.fingerprint(duplicate)
            defer { duplicateFingerprints.insert(fingerprint) }
            guard !duplicateFingerprints.contains(fingerprint) else { continue }
            guard let hash = hashes[duplicate.url],
                  let entry = ledgerByHash[hash],
                  entry.fileName != duplicate.url.lastPathComponent else {
                continue
            }
            // Already reported before a relaunch: stay quiet.
            let alreadyReported = (folderStates[folderID]?.observedOutcomes ?? []).contains {
                $0.kind == .duplicate && $0.key == hash && $0.fileName == duplicate.url.lastPathComponent
            }
            guard !alreadyReported else { continue }
            recordObserved(
                WatchFolderObservedOutcome(kind: .duplicate, key: hash, fileName: duplicate.url.lastPathComponent),
                folderID: folderID
            )
            observedChanged = true
            appendRecent(WatchFolderImportRecord(
                folderID: folderID,
                folderName: folder.configuration.displayName,
                fileURL: duplicate.url,
                fileName: duplicate.url.lastPathComponent,
                status: .skippedDuplicate,
                processedAt: Date()
            ))
        }
        return observedChanged
    }

    private func processSettledFiles(
        _ files: [WatchFolderScanner.DiscoveredFile],
        in folder: ActiveFolder
    ) async -> PassTally {
        var tally = PassTally()
        let folderID = folder.configuration.id
        var duplicateFingerprints = knownDuplicateFingerprints[folderID] ?? []
        // Oversized files reported in an earlier session are never re-probed.
        for observed in folderStates[folderID]?.observedOutcomes ?? [] where observed.kind == .oversized {
            duplicateFingerprints.insert(observed.key)
        }

        // Hash only files whose fingerprint is not already known-duplicate.
        let hashable = files.filter { !duplicateFingerprints.contains(Self.fingerprint($0)) }

        var hashes: [URL: String] = [:]
        var oversized: [(url: URL, detail: String)] = []
        if !hashable.isEmpty {
            let scanner = self.scanner
            let hashed: HashOutcome = await Task.detached(name: "hashWatchFolderFile", priority: .utility) {
                Self.hashOutcome(for: hashable, scanner: scanner)
            }.value
            hashes = hashed.hashes
            oversized = hashed.oversized
        }

        guard !isPaused, activeFolders[folderID] != nil else { return tally }

        // Record oversized files as failures exactly once, keyed by fingerprint
        // so a later pass never re-reads or re-reports them.
        // Observed outcomes are saved once, after both loops below, not once
        // per file: a folder with many new oversized files must not write the
        // whole store for each one.
        var observedChanged = false
        if !oversized.isEmpty {
            let recorded = recordOversized(
                oversized, among: files, in: folder, duplicateFingerprints: &duplicateFingerprints
            )
            tally.failed += recorded.failed
            observedChanged = recorded.observedChanged
            knownDuplicateFingerprints[folderID] = duplicateFingerprints
        }

        let state = folderStates[folderID] ?? WatchFolderState(folderID: folderID)
        let hashedFiles = files.filter { hashes[$0.url] != nil }
        let result = scanner.classify(
            files: hashedFiles,
            state: state,
            contentHashes: hashes,
            decoderVersion: WorkoutImporterFactory.decoderVersion
        )

        // Ledgered content whose file is unchanged needs no new record and
        // no re-hash next pass: remember the fingerprint. A skip row is
        // recorded only for a *newly seen* duplicate under a different name
        // (a rename or copy) — the unchanged original stays silent so every
        // successful import does not produce a second row.
        if recordRenamedDuplicates(
            result.duplicates, hashes: hashes, state: state, in: folder,
            duplicateFingerprints: &duplicateFingerprints
        ) {
            observedChanged = true
        }
        knownDuplicateFingerprints[folderID] = duplicateFingerprints
        // Both loops above run without a suspension point, so one save here
        // covers every outcome they recorded, before any import can await.
        if observedChanged {
            persist()
        }

        await importCandidates(result.candidates, hashes: hashes, in: folder, tally: &tally)
        return tally
    }

    /// Imports each candidate while the folder stays active and unpaused,
    /// and adds each outcome to the pass tally.
    private func importCandidates(
        _ candidates: [WatchFolderScanner.DiscoveredFile],
        hashes: [URL: String],
        in folder: ActiveFolder,
        tally: inout PassTally
    ) async {
        let folderID = folder.configuration.id
        for candidate in candidates {
            guard !isPaused, activeFolders[folderID] != nil else { break }
            guard canImportNow() else {
                // Busy with a user-initiated operation: leave as candidate,
                // retried next pass without ledgering.
                continue
            }
            let outcome = await processCandidate(
                candidate,
                folder: folder,
                hash: hashes[candidate.url] ?? ""
            )
            switch outcome {
            case .imported: tally.imported += 1
            case .failed: tally.failed += 1
            case .awaitingReview: tally.awaitingReview += 1
            case .skippedDuplicate, .none: break
            }
        }
    }

    private func processCandidate(
        _ file: WatchFolderScanner.DiscoveredFile,
        folder: ActiveFolder,
        hash: String
    ) async -> WatchFolderImportOutcome? {
        let folderID = folder.configuration.id
        guard let configuration = folders.first(where: { $0.id == folderID }),
              !isEffectivelyPaused(configuration), let importExecutor
        else { return nil }
        let execution = await importExecutor(file.url, configuration)
        // A cancelled import is not a failed file: no row, no ledger entry.
        guard !execution.wasCancelled else { return nil }

        switch execution.outcome {
        case .awaitingReview:
            guard !hash.isEmpty else { return nil }
            var state = folderStates[folderID] ?? WatchFolderState(folderID: folderID)
            guard state.pendingReview[hash] == nil else { return nil }
            state.pendingReview[hash] = WatchFolderPendingReviewEntry(
                filePath: file.url.path,
                fileName: file.url.lastPathComponent,
                queuedAt: Date()
            )
            folderStates[folderID] = state
            pendingReviewBanner = PendingReviewBanner(
                folderID: folderID,
                folderName: configuration.displayName,
                fileName: file.url.lastPathComponent,
                fileURL: file.url
            )
            appendRecent(WatchFolderImportRecord(
                folderID: folderID,
                folderName: configuration.displayName,
                fileURL: file.url,
                fileName: file.url.lastPathComponent,
                status: .awaitingReview,
                processedAt: Date()
            ))
            persist()
            return .awaitingReview

        case .imported, .skippedDuplicate, .failed:
            appendRecent(WatchFolderImportRecord(
                folderID: folderID,
                folderName: configuration.displayName,
                fileURL: file.url,
                fileName: file.url.lastPathComponent,
                status: Self.status(for: execution.outcome),
                processedAt: Date(),
                failureDetail: execution.failureDetail,
                detail: execution.detail
            ))
            ledger(hash: hash, outcome: execution.outcome, file: file, folderID: folderID)
            persist()
            return execution.outcome
        }
    }

    /// Called after the FIT review sheet resolves a queued file: every
    /// pending entry for the file is removed, and the content the sheet
    /// reviewed is ledgered so it never requeues. An entry matches by the
    /// file's current content hash or by its path. The path matters because
    /// the file may have been rewritten since it was queued, which leaves its
    /// entry under the old content's hash; that content was never reviewed,
    /// so it is not ledgered. A file that is unreadable now (moved or
    /// deleted) matches by path alone and ledgers nothing.
    ///
    /// `reviewedHash`, when given, is the content hash taken before a review
    /// that read the file itself. The outcome is then ledgered only if the
    /// file still has that content; a file replaced meanwhile leaves the
    /// queue unledgered, and the next scan takes its new content.
    func resolvePendingReview(
        fileURL: URL,
        outcome: WatchFolderImportOutcome,
        reviewedHash: String?? = nil
    ) {
        let normalizedTarget = fileURL.resolvingSymlinksInPath()
        let currentHash = (try? scanner.contentHash(for: fileURL)).flatMap { $0.isEmpty ? nil : $0 }
        let hash = reviewedHash.map { $0 == currentHash ? currentHash : nil } ?? currentHash
        for (folderID, var state) in folderStates {
            let keys = state.pendingReview.filter { key, entry in
                key == hash || URL(fileURLWithPath: entry.filePath).resolvingSymlinksInPath() == normalizedTarget
            }.keys
            guard !keys.isEmpty else { continue }
            for key in keys {
                state.pendingReview.removeValue(forKey: key)
            }
            if let hash {
                state.ledger.removeAll { $0.contentSHA256 == hash }
                state.ledger.append(WatchFolderLedgerEntry(
                    contentSHA256: hash,
                    fileName: fileURL.lastPathComponent,
                    outcome: outcome,
                    processedAt: Date(),
                    decoderVersion: WorkoutImporterFactory.decoderVersion
                ))
                trimLedger(&state)
            }
            folderStates[folderID] = state
        }
        if pendingReviewBanner?.fileURL.resolvingSymlinksInPath() == normalizedTarget {
            pendingReviewBanner = nil
            surfaceNextPendingReview()
        }
        persist()
    }

    // MARK: - Helpers

    private static func status(
        for outcome: WatchFolderImportOutcome
    ) -> WatchFolderImportRecord.Status {
        switch outcome {
        case .imported: return .imported
        case .skippedDuplicate: return .skippedDuplicate
        case .failed: return .failed
        case .awaitingReview: return .awaitingReview
        }
    }

    private static func fingerprint(_ file: WatchFolderScanner.DiscoveredFile) -> String {
        "\(file.byteSize)|\(Int(file.contentModificationDate.timeIntervalSince1970 * 1000))|\(file.url.absoluteString)"
    }

    private func ledger(
        hash: String,
        outcome: WatchFolderImportOutcome,
        file: WatchFolderScanner.DiscoveredFile,
        folderID: UUID
    ) {
        guard !hash.isEmpty else { return }
        var state = folderStates[folderID] ?? WatchFolderState(folderID: folderID)
        state.ledger.removeAll { $0.contentSHA256 == hash }
        state.ledger.append(WatchFolderLedgerEntry(
            contentSHA256: hash,
            fileName: file.url.lastPathComponent,
            outcome: outcome,
            processedAt: Date(),
            decoderVersion: WorkoutImporterFactory.decoderVersion
        ))
        trimLedger(&state)
        folderStates[folderID] = state
    }

    /// Remember an outcome so a relaunch does not report it again. An
    /// oversized file that changed replaces its stale fingerprint entry. The
    /// caller saves the store once per pass.
    private func recordObserved(_ outcome: WatchFolderObservedOutcome, folderID: UUID) {
        var state = folderStates[folderID] ?? WatchFolderState(folderID: folderID)
        if outcome.kind == .oversized {
            state.observedOutcomes.removeAll { $0.kind == .oversized && $0.fileName == outcome.fileName }
        }
        state.observedOutcomes.removeAll {
            $0.kind == outcome.kind && $0.key == outcome.key && $0.fileName == outcome.fileName
        }
        state.observedOutcomes.append(outcome)
        let limit = policy.maxLedgerEntriesPerFolder
        if state.observedOutcomes.count > limit {
            state.observedOutcomes = Array(state.observedOutcomes.sorted { $0.observedAt > $1.observedAt }.prefix(limit))
        }
        folderStates[folderID] = state
    }

    private func trimLedger(_ state: inout WatchFolderState) {
        guard state.ledger.count > policy.maxLedgerEntriesPerFolder else { return }
        let sorted = state.ledger.sorted { $0.processedAt > $1.processedAt }
        state.ledger = Array(sorted.prefix(policy.maxLedgerEntriesPerFolder))
    }

    private func appendRecent(_ record: WatchFolderImportRecord) {
        recentImports.insert(record, at: 0)
        if recentImports.count > policy.maxRecentRecords {
            recentImports = Array(recentImports.prefix(policy.maxRecentRecords))
        }
    }

    private func updateFolder(id: UUID, _ mutate: (inout WatchFolderConfiguration) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        var folder = folders[index]
        mutate(&folder)
        folders[index] = folder
        // An active folder keeps its watcher and scoped access but reads the
        // current configuration (#181: a moved folder's new name and path).
        activeFolders[id]?.configuration = folder
    }

    private func persist() {
        var snapshot = FileWatchFolderStore.WatchFolderStoreSnapshot(
            folders: folders,
            states: Array(folderStates.values)
        )
        snapshot.masterPaused = isPaused
        try? store.save(snapshot)
    }
}
