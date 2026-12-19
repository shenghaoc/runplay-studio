import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class AthleteProfileSettingsTests: XCTestCase {

    private func makeWorkout(
        start: Date,
        trainingLoad: TrainingLoadSnapshot?
    ) -> RunWorkout {
        RunWorkout(
            id: UUID(),
            metadata: WorkoutMetadata(name: "Run", activityType: "running", startDate: start),
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 1.3,
                    longitude: 103.8,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: start.addingTimeInterval(1_800),
                    latitude: 1.31,
                    longitude: 103.9,
                    distanceFromStartMeters: 5_000,
                    elapsedSeconds: 1_800
                )
            ],
            summary: RunSummary(
                totalDistanceMeters: 5_000,
                totalElapsedSeconds: 1_800,
                totalActiveSeconds: 1_800,
                averageSpeedMetersPerSecond: 2.8
            ),
            trainingLoad: trainingLoad,
            analysisVersion: RunWorkout.currentAnalysisVersion
        )
    }

    func testUpdateAthleteProfilePersistsThroughStore() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileSettings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let profileStore = FileAthleteProfileStore(rootURL: tempDir)
        let appState = AppState(storeActor: nil, profileStore: profileStore, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        XCTAssertEqual(appState.trainingLoad.athleteProfile, AthleteProfile())

        let profile = AthleteProfile(
            birthYear: 1990,
            restingHeartRateBPM: 52,
            maximumHeartRateBPM: 194,
            trimpCoefficientProfile: .standardFemale
        )
        appState.trainingLoad.updateAthleteProfile(profile)
        XCTAssertEqual(appState.trainingLoad.athleteProfile, profile)
        XCTAssertEqual(profileStore.loadOrDefault(), profile)
    }

    func testStaleCountFollowsProfileRule() {
        let appState = AppState(storeActor: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let current = AthleteProfile(restingHeartRateBPM: 50)
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        appState.showLibrary([
            makeWorkout(
                start: start,
                trainingLoad: TrainingLoadSnapshot(
                    kind: .measured,
                    banisterTRIMP: 50,
                    zoneSeconds: [0, 50, 0, 0, 0],
                    meanHeartRateBPM: 140,
                    validHeartRateSeconds: 1_800,
                    coveredActiveSeconds: 1_800,
                    profile: current
                )
            ),
            makeWorkout(start: start.addingTimeInterval(86_400), trainingLoad: nil),
        ])

        appState.trainingLoad.updateAthleteProfile(current)
        // The never-computed snapshot counts; the matching one does not.
        XCTAssertEqual(appState.trainingLoad.staleTrainingLoadCount, 1)

        let changed = AthleteProfile(restingHeartRateBPM: 55)
        appState.trainingLoad.updateAthleteProfile(changed)
        // Both are stale now: one missing, one computed under the old rule.
        XCTAssertEqual(appState.trainingLoad.staleTrainingLoadCount, 2)
    }

    /// A load computed before a derivation rule change counts as stale when
    /// the change affects the profile, and a load computed under the current
    /// rules does not.
    func testStaleCountIncludesLoadsThatPredateADerivationRuleChange() {
        let appState = AppState(storeActor: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let ignoredYear = AthleteProfile(birthYear: 1900)
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        func load(version: Int) -> TrainingLoadSnapshot {
            TrainingLoadSnapshot(
                kind: .measured,
                banisterTRIMP: 50,
                zoneSeconds: [0, 50, 0, 0, 0],
                meanHeartRateBPM: 140,
                validHeartRateSeconds: 1_800,
                coveredActiveSeconds: 1_800,
                profile: ignoredYear,
                derivationVersion: version
            )
        }
        appState.showLibrary([
            makeWorkout(start: start, trainingLoad: load(version: 0)),
            makeWorkout(
                start: start.addingTimeInterval(86_400),
                trainingLoad: load(version: AthleteProfile.derivationVersion)
            ),
        ])

        appState.trainingLoad.updateAthleteProfile(ignoredYear)
        XCTAssertEqual(appState.trainingLoad.staleTrainingLoadCount, 1)
    }

    func testRecomputePassRefreshesSnapshotsUnderCurrentProfile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileSettings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = FileWorkoutLibraryStore(rootURL: tempDir)
        let storeActor = WorkoutLibraryStoreActor(store: store)

        let workout = makeWorkout(
            start: Date(timeIntervalSince1970: 1_767_225_600),
            trainingLoad: nil
        )
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))

        let appState = AppState(storeActor: storeActor, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.showLibrary([workout])
        appState.hasPersistedLibrary = true

        XCTAssertEqual(appState.trainingLoad.trainingLoadRecomputeState, .idle)
        appState.trainingLoad.recomputeTrainingLoads()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .idle = appState.trainingLoad.trainingLoadRecomputeState { break }
            if case .failed = appState.trainingLoad.trainingLoadRecomputeState { break }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        guard case .idle = appState.trainingLoad.trainingLoadRecomputeState else {
            return XCTFail("recompute did not finish cleanly")
        }
        XCTAssertNotNil(appState.workouts.first?.trainingLoad)
        XCTAssertEqual(appState.trainingLoad.staleTrainingLoadCount, 0)
    }
}
