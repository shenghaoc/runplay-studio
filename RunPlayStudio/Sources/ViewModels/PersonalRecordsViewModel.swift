import Foundation
import RunPlayCore
import SwiftUI

/// UI-facing load state for the Personal Records workspace.
enum PersonalRecordsLoadState: Equatable {
    case idle
    case loading
    case ready
    case empty(PersonalRecordsEmptyReason)
    case failed(String)
}

enum PersonalRecordsEmptyReason: Equatable {
    /// Library has no workouts at all.
    case noWorkouts
    /// The selected scope matched no workouts.
    case scopeExcludedAll
}

/// One-off library backfill state surfaced inline in the Records workspace.
enum PersonalRecordsBackfillState: Equatable {
    case idle
    case running(completedCount: Int, totalCount: Int, currentWorkoutName: String)
    case failed(String)
}

/// Inputs captured per refresh: the whole library plus the lightweight query
/// surface used for scope resolution. Same shape as the Trends inputs because
/// both workspaces resolve scopes identically.
struct PersonalRecordsRefreshInputs: Sendable {
    let workouts: [WorkoutSummary]
    let entries: [WorkoutLibraryEntry]
    let documents: [UUID: WorkoutLibrarySearchDocument]
    let smartCollections: [WorkoutSmartCollection]
    let currentQuery: WorkoutLibraryQuery?

    static let empty = PersonalRecordsRefreshInputs(
        workouts: [],
        entries: [],
        documents: [:],
        smartCollections: [],
        currentQuery: nil
    )
}

/// Strongly typed cache key so library or scope changes invalidate.
private struct PersonalRecordsRequestKey: Hashable {
    struct WorkoutRevision: Hashable {
        let id: UUID
        let analysisVersion: Int
        let startDate: Date?
        /// Record windows are the only persisted input; their identity is the
        /// marker plus per-category window bounds.
        let recordWindowsDigest: String
        /// The biggest-ascent input, which a DEM correction changes without
        /// touching any record window or `analysisVersion`.
        let ascentMeters: Double?
    }

    let workouts: [WorkoutRevision]
    let entriesDigest: String
    let smartCollectionIDs: [UUID]
    let currentQuery: WorkoutLibraryQuery?
    let scopeKind: String
    let scopeCollectionID: UUID?
}

/// Dedicated view model for the Personal Records workspace.
///
/// Owns the scope selection and a cancellable, stale-suppressed aggregation
/// pipeline, plus the inline one-off backfill progress state. Rows derive
/// from stored record windows and summaries only; no route points are walked
/// and no source files are re-parsed.
@MainActor
final class PersonalRecordsViewModel: ObservableObject {
    @Published private(set) var loadState: PersonalRecordsLoadState = .idle
    @Published private(set) var snapshot: PersonalRecordsSnapshot?
    @Published private(set) var isComputing = false
    @Published private(set) var backfillState: PersonalRecordsBackfillState = .idle

    /// Reuses the Trends scope enum and resolver: entire library, the current
    /// All Runs query, or a smart collection all resolve through the same
    /// `WorkoutLibraryQueryService` path as the All Runs table.
    @Published var scope: WorkoutTrendsScope = .entireLibrary

    private let queryService: any WorkoutLibraryQuerying
    private let calendar: Calendar
    private let announcementPolicy: AccessibilityAnnouncementPolicy
    private var computeTask: Task<Void, Never>?
    private var lastKey: PersonalRecordsRequestKey?
    private var cache: [PersonalRecordsRequestKey: PersonalRecordsSnapshot] = [:]
    private var lastInputs: PersonalRecordsRefreshInputs = .empty
    /// Injectable clock for relative date filters in scope resolution (tests).
    var nowProvider: () -> Date = { Date() }

    weak var host: (any PersonalRecordsHost)?
    private let backfillStore: (any PersonalRecordsBackfilling)?
    /// Handle for the active one-off records backfill.
    private var personalRecordsBackfillTask: Task<Void, Never>?
    /// Whether Records has been opened with a user-selected scope this
    /// process. See `TrendsViewModel.hasBeenOpened` for the preselect rule.
    private var hasBeenOpened = false

    init(
        queryService: any WorkoutLibraryQuerying = WorkoutLibraryQueryService(),
        calendar: Calendar = .current,
        backfillStore: (any PersonalRecordsBackfilling)? = nil,
        announcementPolicy: AccessibilityAnnouncementPolicy
    ) {
        self.queryService = queryService
        self.calendar = calendar
        self.backfillStore = backfillStore
        self.announcementPolicy = announcementPolicy
    }

    deinit {
        computeTask?.cancel()
        personalRecordsBackfillTask?.cancel()
    }

    /// The durable scope selection persisted in the application session.
    func sessionState() -> AppSessionPersonalRecordsState {
        var collectionID: UUID?
        if case .smartCollection(let id) = scope {
            collectionID = id
        }
        return AppSessionPersonalRecordsState(
            scopeKindRaw: scope.sessionKindRawValue,
            scopeSmartCollectionID: collectionID
        )
    }

    /// Apply durable scope selection without rebuilding. The visible Records
    /// workspace owns the subsequent refresh.
    func restoreSessionState(_ session: AppSessionPersonalRecordsState) {
        cancel()
        scope = WorkoutTrendsScope.make(
            sessionKindRawValue: session.scopeKindRaw,
            collectionID: session.scopeSmartCollectionID
        )
    }

    /// Cancel in-flight work when leaving the Records workspace. Leaving the
    /// workspace does not cancel a resumable library backfill.
    func cancel() {
        computeTask?.cancel()
        computeTask = nil
        isComputing = false
        if loadState == .loading {
            loadState = snapshot == nil ? .idle : .ready
        }
    }

    /// Human-readable scope title for headers and accessibility.
    var scopeTitle: String {
        switch scope {
        case .entireLibrary:
            return studioLocalized("All Workouts")
        case .currentLibraryFilter:
            return studioLocalized("Current All Runs Filter")
        case .smartCollection(let id):
            let name = lastInputs.smartCollections.first { $0.id == id }?.name
            return name ?? studioLocalized("Missing Collection")
        }
    }

    // MARK: - Backfill progress

    func backfillStarted(totalCount: Int) {
        backfillState = .running(
            completedCount: 0,
            totalCount: totalCount,
            currentWorkoutName: ""
        )
    }

    func backfillProgress(
        completedCount: Int,
        totalCount: Int,
        currentWorkoutName: String
    ) {
        backfillState = .running(
            completedCount: completedCount,
            totalCount: totalCount,
            currentWorkoutName: currentWorkoutName
        )
    }

    func backfillFinished(failureMessage: String?) {
        backfillState = failureMessage.map { .failed($0) } ?? .idle
    }

    // MARK: - Refresh

    /// Recompute when the library, All Runs state, scope, or backfill output
    /// changes.
    /// The cache key: each workout's record-relevant revision, the library
    /// entries, the smart collections, the query and the scope.
    private func requestKey(for inputs: PersonalRecordsRefreshInputs) -> PersonalRecordsRequestKey {
        PersonalRecordsRequestKey(
            workouts: inputs.workouts.map {
                PersonalRecordsRequestKey.WorkoutRevision(
                    id: $0.id,
                    analysisVersion: $0.analysisVersion,
                    startDate: WorkoutLibraryEntry.canonicalStartDate(for: $0),
                    recordWindowsDigest: Self.recordWindowsDigest($0.personalRecords),
                    ascentMeters: Self.ascentRevision($0)
                )
            },
            entriesDigest: Self.entriesDigest(inputs.entries),
            smartCollectionIDs: inputs.smartCollections.map(\.id),
            currentQuery: inputs.currentQuery,
            scopeKind: scope.sessionKindRawValue,
            scopeCollectionID: {
                if case .smartCollection(let id) = self.scope { return id }
                return nil
            }()
        )
    }

    /// Ends a cancelled computation of the current request.
    private func finishCancelledCompute(key: PersonalRecordsRequestKey) {
        guard lastKey == key else { return }
        isComputing = false
        if loadState == .loading {
            loadState = snapshot == nil ? .idle : .ready
        }
    }

    func refresh(inputs: PersonalRecordsRefreshInputs) {
        lastInputs = inputs
        let key = requestKey(for: inputs)

        lastKey = key
        computeTask?.cancel()
        computeTask = nil

        if let cached = cache[key] {
            apply(snapshot: cached, inputs: inputs)
            return
        }

        let scope = self.scope
        let calendar = self.calendar
        let queryService = self.queryService
        let now = nowProvider()

        isComputing = true
        loadState = .loading

        computeTask = Task(name: "computePersonalRecords") { [weak self] in
            do {
                let result = try await Self.computeResult(
                    inputs: inputs,
                    scope: scope,
                    now: now,
                    calendar: calendar,
                    queryService: queryService
                )
                guard let self, self.lastKey == key, !Task.isCancelled else { return }
                self.cache[result.key] = result.snapshot
                if self.cache.count > 12 {
                    self.cache.removeAll(keepingCapacity: true)
                    self.cache[result.key] = result.snapshot
                }
                self.apply(snapshot: result.snapshot, inputs: inputs)
            } catch is CancellationError {
                self?.finishCancelledCompute(key: key)
            } catch {
                guard let self, self.lastKey == key else { return }
                self.isComputing = false
                self.loadState = .failed(error.localizedDescription)
            }
        }
    }

    private struct ComputedResult {
        let key: PersonalRecordsRequestKey
        let snapshot: PersonalRecordsSnapshot
    }

    /// Scope resolution and aggregation, off the main actor.
    private nonisolated static func computeResult(
        inputs: PersonalRecordsRefreshInputs,
        scope: WorkoutTrendsScope,
        now: Date,
        calendar: Calendar,
        queryService: any WorkoutLibraryQuerying
    ) async throws -> ComputedResult {
        try Task.checkCancellation()
        let resolution = try await WorkoutTrendsScopeResolver.resolve(
            scope: scope,
            entries: inputs.entries,
            documents: inputs.documents,
            smartCollections: inputs.smartCollections,
            currentQuery: inputs.currentQuery,
            now: now,
            calendar: calendar,
            service: queryService
        )

        try Task.checkCancellation()
        let workouts: [WorkoutSummary]
        if let matching = resolution.matchingWorkoutIDs {
            workouts = inputs.workouts.filter { matching.contains($0.id) }
        } else {
            workouts = inputs.workouts
        }
        return ComputedResult(
            key: PersonalRecordsRequestKey(
                workouts: inputs.workouts.map {
                    PersonalRecordsRequestKey.WorkoutRevision(
                        id: $0.id,
                        analysisVersion: $0.analysisVersion,
                        startDate: WorkoutLibraryEntry.canonicalStartDate(for: $0),
                        recordWindowsDigest: recordWindowsDigest($0.personalRecords),
                        ascentMeters: ascentRevision($0)
                    )
                },
                entriesDigest: entriesDigest(inputs.entries),
                smartCollectionIDs: inputs.smartCollections.map(\.id),
                currentQuery: inputs.currentQuery,
                scopeKind: scope.sessionKindRawValue,
                scopeCollectionID: {
                    if case .smartCollection(let id) = scope { return id }
                    return nil
                }()
            ),
            snapshot: PersonalRecordsAggregator.aggregate(workouts: workouts)
        )
    }

    private func apply(snapshot: PersonalRecordsSnapshot, inputs: PersonalRecordsRefreshInputs) {
        self.snapshot = snapshot
        isComputing = false
        if inputs.workouts.isEmpty {
            loadState = .empty(.noWorkouts)
        } else if snapshot.includedWorkoutCount == 0 {
            loadState = .empty(.scopeExcludedAll)
        } else {
            loadState = .ready
            announcementPolicy.handle(
                .recordsReady(runCount: snapshot.includedWorkoutCount)
            )
        }
    }

    /// Spoken workspace summary for accessibility.
    func accessibilitySummary() -> PersonalRecordsAccessibilitySummary? {
        guard let snapshot else { return nil }
        return PersonalRecordsAccessibilitySummary(
            scopeDescription: scopeTitle,
            snapshot: snapshot
        )
    }

    // MARK: - Digests

    /// The ascent `PersonalRecordsAggregator` ranks for this run.
    private nonisolated static func ascentRevision(_ workout: WorkoutSummary) -> Double? {
        workout.hasCorrectedElevationTotals
            ? workout.summary.elevationGainMeters
            : workout.summary.rawElevationGainMeters
    }

    private nonisolated static func recordWindowsDigest(
        _ records: WorkoutPersonalRecords?
    ) -> String {
        guard let records else { return "nil" }
        var digest = ""
        digest.reserveCapacity(records.windows.count * 24)
        for window in records.windows {
            digest += window.category.rawValue
            digest += ":"
            digest += window.startDistanceMeters.description
            digest += "-"
            digest += window.endDistanceMeters.description
            digest += "@"
            digest += window.paceSecondsPerKilometer.description
            digest += ";"
        }
        return digest
    }

    private nonisolated static func entriesDigest(_ entries: [WorkoutLibraryEntry]) -> String {
        var digest = ""
        digest.reserveCapacity(entries.count * 24)
        for entry in entries {
            digest += entry.id.uuidString
            digest += "|"
            digest += entry.nameNotesRevision
            digest += "|"
            digest += entry.tagRevision
            digest += ";"
        }
        return digest
    }
}

/// What the Personal Records workspace needs from the application state.
@MainActor
protocol PersonalRecordsHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var hasPersistedLibrary: Bool { get }
    var isPersonalRecordsWorkspaceActive: Bool { get }
    /// The smart collection All Runs shows, if any.
    var activeLibrarySmartCollectionID: UUID? { get }
    func personalRecordsRefreshInputs() -> PersonalRecordsRefreshInputs
    /// Replace one in-memory workout without rebuilding the library index.
    /// `isSaved` is false when the workout is newer than its file.
    func replaceInMemoryWorkout(_ workout: RunWorkout, isSaved: Bool)
    func bumpPersonalRecordsLibraryRevision()
    func requestSessionSave(replay: Bool)
}

// MARK: - Workspace opening, refresh and library backfill

extension PersonalRecordsViewModel {
    /// Called when the Records workspace opens.
    ///
    /// When All Runs currently shows a smart collection and Records is still
    /// on the entire-library default, the scope preselects that collection so
    /// records respect the active filter (same first-open rule as Trends).
    func prepareForOpen() {
        if !hasBeenOpened,
           case .entireLibrary = scope,
           let id = host?.activeLibrarySmartCollectionID {
            scope = .smartCollection(id)
        }
        hasBeenOpened = true
    }

    /// Gather current library/query state and re-aggregate Personal Records.
    func refreshPersonalRecords() {
        guard let host else { return }
        refresh(inputs: host.personalRecordsRefreshInputs())
    }

    /// Start the one-off library backfill for snapshots that predate record
    /// computation. Auto-starts the first time the Records workspace opens
    /// with pending work; never runs during library load. Each computed
    /// snapshot is applied in memory as it arrives so no work is lost, and
    /// the table re-aggregates once when the pass ends; cancellation keeps
    /// every completed snapshot and the pass resumes on the next open.
    func startPersonalRecordsBackfillIfNeeded() {
        guard personalRecordsBackfillTask == nil,
              let backfillStore,
              let host,
              host.hasPersistedLibrary,
              host.workouts.contains(where: { $0.personalRecords == nil }) else {
            return
        }
        // The pass walks the whole manifest, skipping snapshots that already
        // carry records, and reports progress against that total. Seeding the
        // banner with the pending count instead would make the first real
        // update jump to a different denominator.
        backfillStarted(totalCount: host.workouts.count)
        let applyUpdate: @Sendable (
            WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate
        ) -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                self.applyPersonalRecordsBackfillUpdate(update)
            }
        }
        personalRecordsBackfillTask = Task(name: "backfillPersonalRecords") { [weak self] in
            let result = await backfillStore.backfillPersonalRecords(
                policy: .runningDefault,
                progress: applyUpdate
            )
            self?.finishPersonalRecordsBackfill(result)
        }
    }

    private func applyPersonalRecordsBackfillUpdate(
        _ update: WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate
    ) {
        guard let host,
              host.isPersonalRecordsWorkspaceActive || personalRecordsBackfillTask != nil else {
            return
        }
        backfillProgress(
            completedCount: update.completedCount,
            totalCount: update.totalCount,
            currentWorkoutName: update.currentWorkoutName
        )
        guard let computed = update.computedWorkout else {
            return
        }
        host.replaceInMemoryWorkout(computed, isSaved: update.isSaved)
        // No library rebuild here: library entries and search documents are
        // derived from metadata and summaries, never from record windows, so
        // a per-workout replaceLibrary would rebuild every entry and re-run
        // the All Runs query once per backfilled run for no visible change.
        //
        // The records-library revision deliberately does not bump here
        // either: a backfill updates workouts one at a time, and each bump
        // would make the visible workout detail re-aggregate the whole
        // library. The single bump in finishPersonalRecordsBackfill covers
        // the pass.
    }

    private func finishPersonalRecordsBackfill(
        _ result: WorkoutLibraryStoreActor.PersonalRecordsBackfillResult
    ) {
        personalRecordsBackfillTask = nil
        let failureMessage = Self.personalRecordsBackfillFailureMessage(result)
        backfillFinished(failureMessage: failureMessage)
        host?.bumpPersonalRecordsLibraryRevision()
        refreshPersonalRecords()
        host?.requestSessionSave(replay: false)
    }

    /// The inline banner text for a finished pass, or `nil` when every
    /// workout was analyzed and saved. Analysis failures are retried the next
    /// time Records opens; a save failure leaves the in-memory snapshot
    /// complete, so only a later launch re-reads the incomplete file.
    static func personalRecordsBackfillFailureMessage(
        _ result: WorkoutLibraryStoreActor.PersonalRecordsBackfillResult
    ) -> String? {
        // Each sentence is localized whole, terminal punctuation included, so
        // a translation controls its own full stop.
        var clauses: [String] = []
        if result.failedCount > 0 {
            clauses.append(
                studioLocalized("\(result.failedCount) runs could not be analyzed; they will be retried the next time you open Records.")
            )
        }
        if result.saveFailureCount > 0 {
            clauses.append(
                studioLocalized("\(result.saveFailureCount) runs were analyzed but could not be saved; they will be recomputed on the next launch.")
            )
        }
        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " ")
    }

    /// Cancel the active records backfill (Records-view Cancel button).
    /// Completed snapshots stay saved; the pass resumes on the next open.
    func cancelPersonalRecordsBackfill() {
        personalRecordsBackfillTask?.cancel()
    }
}

/// One whole-library standing record held by the shown workout.
struct StandingRecordBadge: Identifiable, Equatable {
    let category: PersonalRecordCategory
    let valueText: String

    var id: PersonalRecordCategory { category }
}

// MARK: - Standing records

extension PersonalRecordsViewModel {
    /// Whole-library standing records held by one workout, formatted for the
    /// Overview chips. Extracted as a pure function so the chip semantics
    /// (current holders only; equal-valued ties keep the earlier holder) are
    /// unit-testable without rendering the view.
    static func standingBadges(
        forWorkoutID workoutID: UUID,
        workouts: [WorkoutSummary]
    ) -> [StandingRecordBadge] {
        let snapshot = PersonalRecordsAggregator.aggregate(workouts: workouts)
        var badges: [StandingRecordBadge] = []
        for (category, effort) in snapshot.currentHolders
        where effort.workoutID == workoutID {
            let valueText: String
            if category.isPaceWindow {
                valueText = DisplayFormatter.formatPaceShort(effort.value)
            } else if category == .biggestAscent {
                valueText = DisplayFormatter.formatElevation(effort.value)
            } else {
                valueText = DisplayFormatter.formatDistanceKm(effort.value)
            }
            badges.append(StandingRecordBadge(
                category: category,
                valueText: valueText
            ))
        }
        return badges.sorted { $0.category.rawValue < $1.category.rawValue }
    }
}
