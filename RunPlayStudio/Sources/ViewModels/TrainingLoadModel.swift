import Foundation
import RunPlayCore

/// What the training-load model needs from the application state.
@MainActor
protocol TrainingLoadHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var hasPersistedLibrary: Bool { get }
    var isTrendsWorkspaceActive: Bool { get }
    /// Replace one in-memory workout without rebuilding the library index.
    /// `isSaved` is false when the workout is newer than its file.
    func replaceInMemoryWorkout(_ workout: RunWorkout, isSaved: Bool)
    func refreshTrends()
    func requestSessionSave(replay: Bool)
    func presentError(_ message: String)
}

/// Owns the local athlete profile and the training-load passes: the
/// one-off library backfill (progress in the Trends banner) and the
/// explicit recompute (progress in Settings).
@MainActor
final class TrainingLoadModel: ObservableObject {
    /// Local-only athlete profile for training-load computation. Loaded once
    /// at startup; edits go through `updateAthleteProfile`.
    @Published private(set) var athleteProfile = AthleteProfile()

    /// Settings-scene progress for an explicit training-load recompute.
    /// Feature-local published state, never a library-wide token.
    @Published private(set) var trainingLoadRecomputeState: TrainingLoadRecomputeState = .idle

    weak var host: (any TrainingLoadHost)?
    private let store: (any TrainingLoadBackfilling)?
    private let profileStore: (any AthleteProfileStoring)?
    /// The Trends banner that shows backfill progress.
    private let trends: TrendsViewModel
    /// Handle for the active one-off training-load backfill.
    private var trainingLoadBackfillTask: Task<Void, Never>?

    init(
        store: (any TrainingLoadBackfilling)?,
        profileStore: (any AthleteProfileStoring)?,
        trends: TrendsViewModel
    ) {
        self.store = store
        self.profileStore = profileStore
        self.trends = trends
        if let profileStore {
            athleteProfile = profileStore.loadOrDefault()
        }
    }

    deinit {
        trainingLoadBackfillTask?.cancel()
    }

    /// Start the one-off library backfill for snapshots that predate
    /// training-load computation. Auto-starts the first time Trends opens
    /// with pending work; never runs during library load. Profile-change
    /// recomputes go through the same store-actor pass but are
    /// user-triggered, so a custom profile never forces a full disk walk on
    /// every open. Each computed snapshot is applied in memory as it
    /// arrives; Trends recomputes once when the pass ends. Cancellation
    /// keeps every completed snapshot and the pass resumes on the next open.
    func startTrainingLoadBackfillIfNeeded() {
        guard trainingLoadBackfillTask == nil,
              let store,
              let host,
              host.hasPersistedLibrary,
              host.workouts.contains(where: { $0.trainingLoad == nil }) else {
            return
        }
        trends.trainingLoadBackfillStarted(totalCount: host.workouts.count)
        let applyUpdate: @Sendable (
            WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate
        ) -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                self.applyTrainingLoadBackfillUpdate(update)
            }
        }
        let profile = athleteProfile
        trainingLoadBackfillTask = Task(name: "backfillTrainingLoad") { [weak self] in
            let result = await store.backfillTrainingLoad(
                profile: profile,
                referenceYear: Calendar.current.component(.year, from: Date()),
                progress: applyUpdate
            )
            self?.finishTrainingLoadBackfill(result)
        }
    }

    private func applyTrainingLoadBackfillUpdate(
        _ update: WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate
    ) {
        guard let host,
              host.isTrendsWorkspaceActive || trainingLoadBackfillTask != nil else {
            return
        }
        trends.trainingLoadBackfillProgress(
            completedCount: update.completedCount,
            totalCount: update.totalCount,
            currentWorkoutName: update.currentWorkoutName
        )
        guard let computed = update.computedWorkout else {
            return
        }
        host.replaceInMemoryWorkout(computed, isSaved: update.isSaved)
        // No library rebuild and no revision bump per workout: entries and
        // search documents derive from metadata and summaries, never from
        // training loads. The single refresh after the pass covers Trends,
        // whose cache key carries each snapshot's training-load digest.
    }

    private func finishTrainingLoadBackfill(
        _ result: WorkoutLibraryStoreActor.TrainingLoadBackfillResult
    ) {
        trainingLoadBackfillTask = nil
        trends.trainingLoadBackfillFinished(
            failureMessage: Self.trainingLoadBackfillFailureMessage(result)
        )
        host?.refreshTrends()
        host?.requestSessionSave(replay: false)
    }

    private static func trainingLoadBackfillFailureMessage(
        _ result: WorkoutLibraryStoreActor.TrainingLoadBackfillResult
    ) -> String? {
        if result.failedCount > 0 && result.saveFailureCount > 0 {
            return studioLocalized("Training load could not be computed for \(result.failedCount) runs and could not be saved for \(result.saveFailureCount) runs. They will be retried next time Trends opens.")
        }
        if result.failedCount > 0 {
            return studioLocalized("Training load could not be computed for \(result.failedCount) runs. They will be retried next time Trends opens.")
        }
        if result.saveFailureCount > 0 {
            return studioLocalized("Training load could not be saved for \(result.saveFailureCount) runs. They will be retried next time Trends opens.")
        }
        return nil
    }

    /// Whether a training-load pass (backfill or recompute) is running.
    var trainingLoadBackfillTaskActive: Bool {
        trainingLoadBackfillTask != nil
    }

    /// Workouts whose stored load is missing, was computed under a different
    /// profile, or predates a derivation rule change that affects the
    /// profile — exactly what an explicit recompute would fix.
    var staleTrainingLoadCount: Int {
        let profile = athleteProfile
        let referenceYear = Calendar.current.component(.year, from: Date())
        return host?.workouts.count {
            $0.trainingLoad?.isCurrent(for: profile, referenceYear: referenceYear) != true
        } ?? 0
    }

    /// Explicit, user-triggered recompute over the whole library under the
    /// current profile. The same resumable store-actor pass as the backfill;
    /// progress reports to the Settings scene instead of the Trends banner.
    func recomputeTrainingLoads() {
        guard trainingLoadBackfillTask == nil,
              let store,
              let host,
              host.hasPersistedLibrary else {
            return
        }
        trainingLoadRecomputeState = .running(
            completedCount: 0,
            totalCount: host.workouts.count,
            currentWorkoutName: ""
        )
        let applyUpdate: @Sendable (
            WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate
        ) -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                self.applyTrainingLoadRecomputeUpdate(update)
            }
        }
        let profile = athleteProfile
        trainingLoadBackfillTask = Task { [weak self] in
            let result = await store.backfillTrainingLoad(
                profile: profile,
                referenceYear: Calendar.current.component(.year, from: Date()),
                progress: applyUpdate
            )
            self?.finishTrainingLoadRecompute(result)
        }
    }

    /// Cancel the active pass; completed snapshots stay saved and the pass
    /// resumes on the next trigger.
    func cancelTrainingLoadPass() {
        trainingLoadBackfillTask?.cancel()
    }

    private func applyTrainingLoadRecomputeUpdate(
        _ update: WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate
    ) {
        applyTrainingLoadBackfillUpdate(update)
        trainingLoadRecomputeState = .running(
            completedCount: update.completedCount,
            totalCount: update.totalCount,
            currentWorkoutName: update.currentWorkoutName
        )
    }

    private func finishTrainingLoadRecompute(
        _ result: WorkoutLibraryStoreActor.TrainingLoadBackfillResult
    ) {
        trainingLoadRecomputeState = Self.trainingLoadBackfillFailureMessage(result)
            .map { .failed($0) } ?? .idle
        // Shared completion (resets the task, refreshes Trends once).
        finishTrainingLoadBackfill(result)
    }

    /// Persist a profile edit. Loads computed under a different profile are
    /// stale by the snapshot's own rule; recompute is explicit so a profile
    /// edit never kicks off silent background work.
    func updateAthleteProfile(_ profile: AthleteProfile) {
        athleteProfile = profile
        if let profileStore {
            do {
                try profileStore.save(profile)
            } catch {
                host?.presentError(studioLocalized("Athlete profile could not be saved: \(error.localizedDescription)"))
            }
        }
    }

    /// Recompute one workout's load under `profile` (import re-stamp).
    func recomputeTrainingLoad(
        for workout: RunWorkout,
        profile: AthleteProfile
    ) throws -> TrainingLoadSnapshot? {
        guard profile != AthleteProfile() else { return workout.trainingLoad }
        return try TrainingLoadCalculator.compute(
            for: workout,
            profile: profile,
            referenceYear: Calendar.current.component(.year, from: Date())
        )
    }
}
