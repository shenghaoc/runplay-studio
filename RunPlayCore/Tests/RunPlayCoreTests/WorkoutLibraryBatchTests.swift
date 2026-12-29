import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite final class WorkoutLibraryBatchTests {
    private let tempDir: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatchTests-\(UUID().uuidString)")
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeWorkout(name: String = "W") -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<3 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(i)),
                latitude: 37 + Double(i) * 0.0001,
                longitude: -122,
                distanceFromStartMeters: Double(i) * 10,
                elapsedSeconds: Double(i)
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 20, totalElapsedSeconds: 2)
        )
    }

    @Test func testEmptyBatchCommitIsNoOp() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let token = try await actor.beginBatchImport()
        let ids = try await actor.commitBatchImport(token, selectedWorkoutID: nil)
        #expect(ids.isEmpty)
        #expect(try store.loadState() == nil)
    }

    /// Small files are read ahead up to the window. After a file over the
    /// limit, none is read before that run is staged.
    @Test(arguments: [(1, [0, 0, 0, 0, 1, 2]), (WorkoutBatchImport.maxHeldBytes + 1, [0, 1, 2, 3, 4, 5])])
    func testLargeFilesNarrowTheParseWindow(byteCount: Int, stagedAtRead: [Int]) async throws {
        let staged = Mutex(0)
        let seen = Mutex<[Int]>([])
        let report = try await WorkoutBatchImport.run(
            count: 6,
            unreadableInScanCount: 0,
            parseWindow: 4,
            into: WorkoutLibraryStoreActor(store: store),
            elevationCorrection: nil,
            progress: { progress in staged.withLock { $0 = progress.completedCount } },
            read: { index -> WorkoutBatchRead<Int> in
                seen.withLock { $0.append(staged.withLock { $0 }) }
                return .parse(index, byteCount: byteCount)
            },
            parse: { _ in .skipped }
        )
        #expect(report.skippedCount == 6)
        #expect(seen.withLock { $0 } == stagedAtRead)
    }

    @Test func testBatchListsItsRunsOnlyAtTheCommit() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w1 = makeWorkout(name: "One")
        let w2 = makeWorkout(name: "Two")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w1, in: token)
        try await actor.stageWorkout(w2, in: token)

        // Library still missing until commit.
        #expect(try store.loadState() == nil)

        let committed = try await actor.commitBatchImport(token, selectedWorkoutID: w2.id)
        #expect(Set(committed) == Set([w1.id, w2.id]))

        let state = try store.savedState()
        #expect(state.workoutIDs == [w1.id, w2.id])
        #expect(state.selectedWorkoutID == w2.id)
        #expect(store.hasData(for: w1.id))
        #expect(store.hasData(for: w2.id))
    }

    @Test func testRollbackRemovesStaging() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w = makeWorkout()
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w, in: token)
        await actor.rollbackBatchImport(token)
        #expect(try store.loadState() == nil)
        #expect(!store.hasData(for: w.id))
    }

    @Test func testDuplicateIDInBatchRejected() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w = makeWorkout()
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w, in: token)
        await #expect(throws: WorkoutLibraryStoreError.duplicateWorkoutID(w.id)) {
            try await actor.stageWorkout(w, in: token)
        }
        await actor.rollbackBatchImport(token)
    }

    /// Over the group limit, so staging has to write data before the commit.
    private func makeLargeWorkout(name: String) -> RunWorkout {
        var workout = makeWorkout(name: name)
        workout.metadata.notes = String(repeating: "x", count: 4_100_000)
        return workout
    }

    /// A run with a staged run's ID can be added while the batch is open. The
    /// batch must not write over it, neither while staging nor afterwards.
    @Test func testStagingNeverReplacesARunAddedMeanwhile() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let staged = makeWorkout(name: "Staged")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(staged, in: token)

        var added = staged
        added.metadata.name = "Added"
        try await actor.addWorkout(added, select: true)

        await #expect(throws: WorkoutLibraryStoreError.duplicateWorkoutID(staged.id)) {
            try await actor.stageWorkout(makeLargeWorkout(name: "Large"), in: token)
        }
        #expect(try store.loadWorkout(id: added.id) == added)
        await actor.rollbackBatchImport(token)
        #expect(try store.loadWorkout(id: added.id) == added)
    }

    @Test func testStagedDataIsWrittenInGroupsAndStaysInvisible() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let listed = makeWorkout(name: "Listed")
        try await actor.addWorkout(listed, select: true)
        let large = makeLargeWorkout(name: "Large")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(large, in: token)

        #expect(store.hasData(for: large.id), "a full group is written while staging")
        #expect(try store.savedState().workoutIDs == [listed.id])

        try await actor.commitBatchImport(token, selectedWorkoutID: nil)
        let reopened = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        #expect(try reopened.savedState().workoutIDs == [listed.id, large.id])
        #expect(try reopened.loadWorkout(id: large.id) == large)
    }

    @Test func testCancelledBatchDeletesItsDataAndNothingElse() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let listed = makeWorkout(name: "Listed")
        try await actor.addWorkout(listed, select: true)
        let large = makeLargeWorkout(name: "Large")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(large, in: token)

        await actor.rollbackBatchImport(token)

        #expect(try store.payloadCount() == 1)
        #expect(store.hasData(for: listed.id))
        #expect(try store.savedState().workoutIDs == [listed.id])
    }

    /// The app ended with a batch open: the next launch keeps the library and
    /// deletes what the batch left.
    @Test func testInterruptedBatchIsDeletedAtTheNextLaunch() async throws {
        let listed = makeWorkout(name: "Listed")
        let large = makeLargeWorkout(name: "Large")
        do {
            let actor = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir))
            try await actor.addWorkout(listed, select: true)
            let token = try await actor.beginBatchImport()
            try await actor.stageWorkout(large, in: token)
        }

        let reopened = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        let actor = WorkoutLibraryStoreActor(store: reopened)
        guard case .workouts(let loaded, _, _, _, let warning) = await actor.loadLibrary() else {
            Issue.record("Expected .workouts"); return
        }
        #expect(loaded.map(\.id) == [listed.id])
        #expect(warning == nil)
        #expect(reopened.hasData(for: large.id), "loading the list does not read or delete data")

        await actor.recoverStaleState()
        #expect(!reopened.hasData(for: large.id))
        #expect(try reopened.loadWorkout(id: listed.id) == listed)
    }

    @Test func testRecoveryLeavesAnActiveBatchAlone() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let large = makeLargeWorkout(name: "Large")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(large, in: token)

        await actor.recoverStaleState()
        #expect(store.hasData(for: large.id))

        try await actor.commitBatchImport(token, selectedWorkoutID: large.id)
        #expect(try store.loadWorkout(id: large.id) == large)
    }

    /// A commit that fails leaves the library as it was and no data behind.
    @Test func testFailedCommitLeavesTheLibraryAsItWas() async throws {
        let listed = makeWorkout(name: "Listed")
        try store.save(WorkoutLibraryState(workoutIDs: [listed.id]), writing: [listed])
        let before = try store.savedState()
        let fails = Mutex(false)
        let failing = SwiftDataWorkoutLibraryStore(rootURL: tempDir) {
            if fails.withLock({ $0 }) {
                fails.withLock { $0 = false }
                throw WorkoutLibraryError.writeFailed("simulated")
            }
        }
        let actor = WorkoutLibraryStoreActor(store: failing)
        let large = makeLargeWorkout(name: "Large")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(large, in: token)
        fails.withLock { $0 = true }

        await #expect(throws: WorkoutLibraryError.writeFailed("simulated")) {
            try await actor.commitBatchImport(token, selectedWorkoutID: large.id)
        }

        let reopened = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        #expect(try reopened.savedState() == before)
        #expect(try reopened.payloadCount() == 1)
        #expect(await !actor.hasActiveBatch)
    }

    @Test func testConcurrentBatchConflict() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        _ = try await actor.beginBatchImport()
        await #expect(throws: (any Error).self) {
            _ = try await actor.beginBatchImport()
        }
    }
}
