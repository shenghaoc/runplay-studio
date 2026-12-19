import XCTest
@testable import RunPlayCore

final class TrainingLoadBackfillTests: XCTestCase {

    private var tempDir: URL!
    private var store: FileWorkoutLibraryStore!
    private var actor: WorkoutLibraryStoreActor!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrainingLoadBackfillTests-\(UUID().uuidString)")
        store = FileWorkoutLibraryStore(rootURL: tempDir)
        actor = WorkoutLibraryStoreActor(store: store)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - Helpers

    /// A workout with 30 minutes of usable heart rate at reserve 0.5 under
    /// the reference profile (resting 50, maximum 150).
    private func makeWorkout(
        id: UUID = UUID(),
        withHeartRate: Bool = true,
        start: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0...60 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(index) * 30),
                latitude: 37,
                longitude: -122,
                altitudeMeters: 100,
                distanceFromStartMeters: 90 * Double(index),
                elapsedSeconds: Double(index) * 30,
                heartRateBPM: withHeartRate ? 100 : nil
            ))
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: "Run", startDate: start),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(
                totalDistanceMeters: 5_400,
                totalElapsedSeconds: 1_800,
                averageSpeedMetersPerSecond: 3
            )
        )
    }

    private let profile = AthleteProfile(restingHeartRateBPM: 50, maximumHeartRateBPM: 150)

    /// Seed workouts through the synchronous store, matching the existing
    /// store-actor test convention.
    private func seed(_ workouts: [RunWorkout]) throws {
        for workout in workouts {
            try store.saveWorkout(workout)
        }
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: workouts.map(\.id),
            selectedWorkoutID: workouts.first?.id
        ))
    }

    /// Locked recorder so the `@Sendable` progress closure can count updates
    /// without mutating captured state.
    private final class UpdateRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var countStorage = 0
        private var updateStorage: [WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate] = []

        func append(_ update: WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate) {
            lock.lock()
            defer { lock.unlock() }
            countStorage += 1
            updateStorage.append(update)
        }

        var updates: [WorkoutLibraryStoreActor.TrainingLoadBackfillUpdate] {
            lock.lock()
            defer { lock.unlock() }
            return updateStorage
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return countStorage
        }
    }

    // MARK: - Backfill passes

    func testBackfillFillsMissingAndSkipsCurrent() async throws {
        let missing = makeWorkout(id: UUID())
        var current = makeWorkout(id: UUID())
        current.trainingLoad = try TrainingLoadCalculator.compute(
            heartRateSamples: current.heartRateSamples,
            activeSeconds: current.summary.totalActiveSeconds,
            averageSpeedMetersPerSecond: 3,
            profile: profile,
            referenceYear: 2026
        )
        try seed([current, missing])

        let recorder = UpdateRecorder()
        let result = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026) { update in
            recorder.append(update)
        }

        XCTAssertEqual(result.computedCount, 1)
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.saveFailureCount, 0)
        XCTAssertEqual(recorder.count, 2)

        let reloaded = try store.loadWorkout(id: missing.id)
        XCTAssertEqual(reloaded.trainingLoad?.kind, .measured)
        XCTAssertEqual(reloaded.trainingLoad?.banisterTRIMP ?? 0, 30 * 0.5 * 0.64 * exp(0.96), accuracy: 1e-9)
    }

    /// A computed load whose file could not be written is still reported,
    /// and says that it is newer than its file.
    func testUpdateSaysWhenTheComputedWorkoutCouldNotBeSaved() async throws {
        let workout = makeWorkout()
        let failing = WorkoutSaveFailingStore(workout: workout)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: failing)

        let recorder = UpdateRecorder()
        let result = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026) { update in
            recorder.append(update)
        }

        XCTAssertEqual(result.saveFailureCount, 1)
        XCTAssertEqual(recorder.updates.map(\.isSaved), [false])
        XCTAssertEqual(recorder.updates.first?.computedWorkout?.trainingLoad?.kind, .measured)

        // The next pass can write it.
        failing.failsSaves = false
        let again = UpdateRecorder()
        _ = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026) { again.append($0) }
        XCTAssertEqual(again.updates.map(\.isSaved), [true])
    }

    /// A stored load computed before a derivation rule change recomputes
    /// once when the change affects its profile. The profile is unchanged;
    /// only the rule version moved. The load it produces is current, so the
    /// next pass skips it.
    func testBackfillRecomputesALoadWhoseDerivationRuleChangedOnce() async throws {
        let ignoredYear = AthleteProfile(birthYear: 1900)
        var legacy = makeWorkout(id: UUID())
        legacy.trainingLoad = TrainingLoadSnapshot(
            kind: .measured,
            banisterTRIMP: -1,
            zoneSeconds: [1_800, 0, 0, 0, 0],
            meanHeartRateBPM: 100,
            validHeartRateSeconds: 1_800,
            coveredActiveSeconds: 1_800,
            profile: ignoredYear,
            derivationVersion: 0
        )
        var fresh = makeWorkout(id: UUID())
        fresh.trainingLoad = try TrainingLoadCalculator.compute(
            heartRateSamples: fresh.heartRateSamples,
            activeSeconds: fresh.summary.totalActiveSeconds,
            averageSpeedMetersPerSecond: 3,
            profile: ignoredYear,
            referenceYear: 2026
        )
        try seed([legacy, fresh])

        let first = await actor.backfillTrainingLoad(profile: ignoredYear, referenceYear: 2026)
        XCTAssertEqual(first.computedCount, 1)
        XCTAssertEqual(first.skippedCount, 1)
        XCTAssertEqual(first.failedCount, 0)

        let reloaded = try store.loadWorkout(id: legacy.id)
        XCTAssertEqual(
            reloaded.trainingLoad,
            fresh.trainingLoad,
            "the same route recomputes to the same load under the current rules"
        )

        let second = await actor.backfillTrainingLoad(profile: ignoredYear, referenceYear: 2026)
        XCTAssertEqual(second.computedCount, 0)
        XCTAssertEqual(second.skippedCount, 2)
    }

    /// A profile change makes previously current loads stale; the same pass
    /// corrects them. One rule covers never-computed and stale snapshots.
    func testProfileChangeMakesLoadsStaleAndRecomputeCorrects() async throws {
        let workout = makeWorkout()
        try seed([workout])
        _ = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026)

        let changedProfile = AthleteProfile(restingHeartRateBPM: 55, maximumHeartRateBPM: 150)
        let stalePass = await actor.backfillTrainingLoad(profile: changedProfile, referenceYear: 2026)
        XCTAssertEqual(stalePass.computedCount, 1)
        XCTAssertEqual(stalePass.skippedCount, 0)

        let reloaded = try store.loadWorkout(id: workout.id)
        XCTAssertEqual(reloaded.trainingLoad?.profile, changedProfile)

        let freshPass = await actor.backfillTrainingLoad(profile: changedProfile, referenceYear: 2026)
        XCTAssertEqual(freshPass.computedCount, 0)
        XCTAssertEqual(freshPass.skippedCount, 1)
    }

    func testHeartRatelessRunBackfillsAsEstimated() async throws {
        let workout = makeWorkout(withHeartRate: false)
        try seed([workout])

        let result = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026)
        XCTAssertEqual(result.computedCount, 1)

        let reloaded = try store.loadWorkout(id: workout.id)
        XCTAssertEqual(reloaded.trainingLoad?.kind, .estimated)
        XCTAssertEqual(reloaded.trainingLoad?.estimateBasis, .paceDuration)
        // Summary carries 5,400 m over 1,800 s → 3 m/s → 10.8 km/h band.
        XCTAssertEqual(reloaded.trainingLoad?.assumedHeartRateReserve, 0.60)
    }

    /// Cancellation ends the pass without counting a failure: completed
    /// snapshots stay saved and the pass resumes on the next run.
    func testCancellationKeepsCompletedWorkAndResumes() async throws {
        try seed((0..<4).map { _ in makeWorkout(id: UUID()) })

        // Locals so the sending Task closure captures values, not the test case.
        let storeActor = actor!
        let currentProfile = profile
        let cancellable = Task<WorkoutLibraryStoreActor.TrainingLoadBackfillResult, Never> {
            await storeActor.backfillTrainingLoad(profile: currentProfile, referenceYear: 2026)
        }
        cancellable.cancel()
        let result = await cancellable.value

        // Whatever ran before cancellation is saved; nothing failed.
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertLessThanOrEqual(result.computedCount + result.skippedCount, 4)

        let resumed = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026)
        XCTAssertEqual(resumed.computedCount + resumed.skippedCount, 4)
        XCTAssertEqual(resumed.failedCount, 0)
    }

    func testEmptyLibraryPassesCleanly() async {
        let result = await actor.backfillTrainingLoad(profile: profile, referenceYear: 2026)
        XCTAssertEqual(result.computedCount, 0)
        XCTAssertEqual(result.skippedCount, 0)
        XCTAssertEqual(result.failedCount, 0)
    }
}

/// One workout whose file can be read; writing it fails while `failsSaves`.
private final class WorkoutSaveFailingStore: WorkoutLibraryPersisting, @unchecked Sendable {
    private var workout: RunWorkout
    var failsSaves = true

    init(workout: RunWorkout) {
        self.workout = workout
    }

    func loadManifest() throws -> WorkoutLibraryManifest {
        WorkoutLibraryManifest(workoutIDs: [workout.id], selectedWorkoutID: workout.id)
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {}

    func loadWorkout(id: UUID) throws -> RunWorkout { workout }

    func saveWorkout(_ workout: RunWorkout) throws {
        if failsSaves {
            throw WorkoutLibraryError.writeFailed("simulated write failure")
        }
        self.workout = workout
    }

    func deleteWorkout(id: UUID) throws {}

    func workoutExists(id: UUID) -> Bool { id == workout.id }
}
