import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// The library-wide DEM pass and the per-workout re-correct and opt-out on
/// `WorkoutLibraryStoreActor`, over the synthetic 2×2 tile set.
@Suite final class DEMElevationLibraryPassTests {
    private let tempDir: URL
    private let store: SwiftDataWorkoutLibraryStore
    private let actor: WorkoutLibraryStoreActor

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DEMElevationLibraryPassTests-\(UUID().uuidString)")
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        actor = WorkoutLibraryStoreActor(store: store)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test func testPassCorrectsEligibleWorkoutsAndSkipsOptedOutAndCurrentOnes() async throws {
        let source = SyntheticDEMTiles(height: 250)
        var optedOut = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        optedOut.demElevationCorrection = DEMElevationCorrection(outcome: .optedOut, tileSet: nil, correctedAt: Date())
        var current = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try DEMElevationCorrector().correct(&current, using: source)
        let fresh = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([optedOut, current, fresh])

        let recorder = PassRecorder()
        let result = await actor.correctElevation(using: source, progress: { recorder.append($0) })

        #expect(result == .init(correctedCount: 1, skippedCount: 2, failedCount: 0, saveFailureCount: 0))
        #expect(recorder.correctedIDs == [fresh.id])
        #expect(recorder.completedCounts == [1, 2, 3])
        let saved = try store.loadWorkout(id: fresh.id)
        #expect(saved.demElevationCorrection?.outcome == .applied)
        #expect(saved.routePoints.allSatisfy { $0.demAltitudeMeters == 250 })
        #expect(try store.loadWorkout(id: optedOut.id).demElevationCorrection?.outcome == .optedOut)

        let again = await actor.correctElevation(using: source)
        #expect(again.correctedCount == 0, "a fully covered library is current")
        #expect(again.skippedCount == 3)
    }

    /// The pass must not claim a correction for a run that has no route, or for
    /// one that no tile covers.
    @Test func testRunsTheTilesCannotCorrectAreNotCountedAsCorrected() async throws {
        let routeless = RunWorkout(metadata: WorkoutMetadata(name: "Treadmill"), source: .healthKit)
        let uncovered = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([routeless, uncovered])

        let result = await actor.correctElevation(using: SyntheticDEMTiles(height: 250, tiles: []))

        #expect(result == .init(
            correctedCount: 0, keptRecordedCount: 1, skippedCount: 1, failedCount: 0, saveFailureCount: 0
        ))
        #expect(try store.loadWorkout(id: routeless.id).demElevationCorrection == nil)
        #expect(try store.loadWorkout(id: uncovered.id).demElevationCorrection?.outcome == .noCoverage)
    }

    /// Barometric altitude outranks every tile sample, so the tiles cover the
    /// run and change nothing.
    @Test func testARunThatKeepsItsBarometricAltitudeIsNotCountedAsCorrected() async throws {
        let barometric = try SyntheticDEMTiles.importedWorkout(sensor: .barometric, recorded: { _ in 100 })
        try seed([barometric])

        let result = await actor.correctElevation(using: SyntheticDEMTiles(height: 250))

        #expect(result == .init(
            correctedCount: 0, keptRecordedCount: 1, skippedCount: 0, failedCount: 0, saveFailureCount: 0
        ))
        let saved = try store.loadWorkout(id: barometric.id)
        #expect(saved.demElevationCorrection?.outcome == .applied)
        #expect(saved.demElevationCorrection?.coverage.keptBarometricPointCount == saved.routePoints.count)
        #expect(saved.routePoints.allSatisfy { $0.demAltitudeMeters == nil })
    }

    /// After a failed save the library still holds the old elevation, so the run
    /// is neither corrected nor one that keeps its recorded elevation.
    @Test func testRunsThatCannotBeSavedAreCountedOnlyAsSaveFailures() async throws {
        let correctable = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        let barometric = try SyntheticDEMTiles.importedWorkout(sensor: .barometric, recorded: { _ in 100 })
        try seed([correctable, barometric])
        let stored = try [correctable, barometric].map { try store.loadWorkout(id: $0.id) }
        let failing = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir) {
            throw CocoaError(.fileWriteOutOfSpace)
        })

        let recorder = PassRecorder()
        let result = await failing.correctElevation(
            using: SyntheticDEMTiles(height: 250), progress: { recorder.append($0) }
        )

        #expect(result == .init(
            correctedCount: 0, keptRecordedCount: 0, skippedCount: 0, failedCount: 0, saveFailureCount: 2
        ))
        #expect(recorder.correctedIDs == [correctable.id, barometric.id])
        #expect(recorder.savedFlags == [false, false])
        let reopened = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        #expect(try stored.map { try reopened.loadWorkout(id: $0.id) } == stored)
    }

    @Test func testAnotherFolderMakesCorrectedWorkoutsStale() async throws {
        let workout = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([workout])
        let first = SyntheticDEMTiles(height: 250)
        _ = await actor.correctElevation(using: first)
        let unchanged = await actor.correctElevation(using: first)
        #expect(unchanged.correctedCount == 0)

        let chosenAgain = SyntheticDEMTiles(height: 260, folderID: UUID())
        let result = await actor.correctElevation(using: chosenAgain)

        #expect(result.correctedCount == 1, "a newly chosen folder re-corrects the library")
        let saved = try store.loadWorkout(id: workout.id)
        #expect(saved.demElevationCorrection?.tileSet == chosenAgain.tileSet)
        #expect(saved.routePoints.allSatisfy { $0.demAltitudeMeters == 260 })
    }

    @Test func testWorkoutsWithUncoveredPointsAreRetriedWithTheSameFolder() async throws {
        let missing = SyntheticDEMTiles.block[3]
        let partial = SyntheticDEMTiles(height: 250, tiles: SyntheticDEMTiles.block.filter { $0 != missing })
        let workout = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([workout])

        _ = await actor.correctElevation(using: partial)
        let firstSave = try store.loadWorkout(id: workout.id)
        let retried = await actor.correctElevation(using: partial)
        #expect(partial.requests.count == 2, "the missing tile may have been added since")
        #expect(retried.correctedCount == 0, "nothing changed, so nothing is saved or reported")
        #expect(retried.skippedCount == 1)
        #expect(try store.loadWorkout(id: workout.id).demElevationCorrection == firstSave.demElevationCorrection)

        let tileAdded = SyntheticDEMTiles(height: 250)
        let completed = await actor.correctElevation(using: tileAdded)
        #expect(completed.correctedCount == 1)
        #expect(try store.loadWorkout(id: workout.id).demElevationCorrection?.coverage.missingTilePointCount == 0)
        let settled = await actor.correctElevation(using: tileAdded)
        #expect(settled.correctedCount == 0)
        #expect(tileAdded.requests.count == 1, "a fully covered workout is not re-checked")
    }

    @Test func testUnloadableWorkoutsAreCountedAndThePassContinues() async throws {
        let workout = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([workout])
        let damaged = RunWorkout()
        var state = try store.savedState()
        state.workoutIDs.insert(damaged.id, at: 0)
        try store.save(state, writing: [damaged])
        try store.damageData(of: damaged.id)

        let result = await actor.correctElevation(using: SyntheticDEMTiles(height: 250))

        #expect(result.failedCount == 1)
        #expect(result.correctedCount == 1)
    }

    @Test func testCancelledPassKeepsCompletedWorkoutsAndResumes() async throws {
        let workouts = try (0..<3).map { _ in try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 }) }
        try seed(workouts)
        let source = SyntheticDEMTiles(height: 250)
        let recorder = PassRecorder()
        let actor = self.actor

        let task = Task {
            await actor.correctElevation(using: source, progress: { update in
                recorder.append(update)
                if update.correctedWorkout != nil { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let partial = await task.value

        #expect(partial.correctedCount == 1)
        #expect(partial.failedCount == 0, "cancellation is not a failure")
        let resumed = await actor.correctElevation(using: source)
        #expect(resumed.correctedCount == 2)
        #expect(resumed.skippedCount == 1)
    }

    /// The pass has read the second run when the first one is reported. An
    /// edit or a delete of the second run then lands before the pass saves it.
    /// With one processor the pass reads one run at a time.
    @Test(.enabled(if: OrderedConcurrentWork.maxConcurrentItems > 1), arguments: [false, true])
    func testAnEditOrADeleteDuringThePassSurvivesIt(deletes: Bool) async throws {
        let workouts = try (0..<2).map { _ in try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 }) }
        try seed(workouts)
        let source = SyntheticDEMTiles(height: 250)
        let recorder = PassRecorder()
        let store = self.store
        let second = workouts[1]

        let result = await actor.correctElevation(using: source, progress: { update in
            recorder.append(update)
            guard update.completedCount == 1 else { return }
            // Each run asks for its tiles once, after it is loaded.
            let deadline = ContinuousClock.now + .seconds(30)
            while source.requests.count < 2, ContinuousClock.now < deadline { usleep(1_000) }
            guard source.requests.count == 2 else {
                Issue.record("The pass did not read the second run ahead")
                return
            }
            do {
                if deletes {
                    var state = try store.savedState()
                    state.workoutIDs.removeAll { $0 == second.id }
                    try store.save(state)
                } else {
                    var edited = second
                    edited.metadata.name = "Edited"
                    try store.saveWorkout(edited)
                }
            } catch {
                Issue.record(error)
            }
        })

        #expect(result == .init(
            correctedCount: deletes ? 1 : 2, skippedCount: 0, failedCount: deletes ? 1 : 0, saveFailureCount: 0
        ))
        let kept = deletes ? [workouts[0].id] : workouts.map(\.id)
        #expect(recorder.correctedIDs == kept)
        #expect(try store.savedState().workoutIDs == kept)
        if deletes {
            #expect(!store.hasData(for: second.id))
        } else {
            let saved = try store.loadWorkout(id: second.id)
            #expect(saved.metadata.name == "Edited")
            #expect(saved.demElevationCorrection?.outcome == .applied)
        }
    }

    @Test func testOptingOutAndBackIn() async throws {
        let source = SyntheticDEMTiles(height: 250)
        let workout = try SyntheticDEMTiles.importedWorkout(recorded: { _ in 100 })
        try seed([workout])
        _ = try await actor.correctElevation(ofWorkout: workout.id, using: source)

        let optedOut = try await actor.setUsesRecordedElevation(true, ofWorkout: workout.id, source: source)
        #expect(optedOut.demElevationCorrection?.outcome == .optedOut)
        #expect(try store.loadWorkout(id: workout.id).routePoints.allSatisfy { $0.demAltitudeMeters == nil })
        let pass = await actor.correctElevation(using: source)
        #expect(pass.skippedCount == 1, "library passes leave an opted-out workout alone")

        let withoutFolder = try await actor.setUsesRecordedElevation(false, ofWorkout: workout.id, source: nil)
        #expect(withoutFolder.demElevationCorrection == nil, "eligible again for a later pass")
        _ = try await actor.setUsesRecordedElevation(true, ofWorkout: workout.id, source: nil)

        let backIn = try await actor.setUsesRecordedElevation(false, ofWorkout: workout.id, source: source)
        #expect(backIn.demElevationCorrection?.outcome == .applied)
        #expect(try store.loadWorkout(id: workout.id).demElevationCorrection?.outcome == .applied)
    }

    @Test func testPerWorkoutEditsRequireALibraryWorkout() async throws {
        try seed([])
        let stranger = UUID()
        await #expect(throws: WorkoutLibraryStoreError.workoutNotInLibrary(stranger)) {
            _ = try await actor.correctElevation(ofWorkout: stranger, using: SyntheticDEMTiles(height: 250))
        }
        await #expect(throws: WorkoutLibraryStoreError.workoutNotInLibrary(stranger)) {
            _ = try await actor.setUsesRecordedElevation(true, ofWorkout: stranger, source: nil)
        }
    }

    // MARK: - Helpers

    private func seed(_ workouts: [RunWorkout]) throws {
        try store.save(
            WorkoutLibraryState(workoutIDs: workouts.map(\.id), selectedWorkoutID: workouts.first?.id),
            writing: workouts
        )
    }

    private final class PassRecorder: Sendable {
        private let updates = Mutex<[WorkoutLibraryStoreActor.DEMElevationPassUpdate]>([])

        func append(_ update: WorkoutLibraryStoreActor.DEMElevationPassUpdate) {
            updates.withLock { $0.append(update) }
        }

        var correctedIDs: [UUID] {
            updates.withLock { $0.compactMap { $0.correctedWorkout?.id } }
        }

        var savedFlags: [Bool] {
            updates.withLock { $0.map(\.isSaved) }
        }

        var completedCounts: [Int] {
            updates.withLock { $0.map(\.completedCount) }
        }
    }
}
