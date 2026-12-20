import Foundation
import Testing
@testable import RunPlayCore

@Suite final class WorkoutLibraryBatchTests {
    private let tempDir: URL
    private let store: FileWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatchTests-\(UUID().uuidString)")
        store = FileWorkoutLibraryStore(rootURL: tempDir)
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
        #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
    }

    @Test func testBatchStagesThenOneManifestWrite() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w1 = makeWorkout(name: "One")
        let w2 = makeWorkout(name: "Two")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w1, in: token)
        try await actor.stageWorkout(w2, in: token)

        // Manifest still missing until commit.
        #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
        #expect(!store.workoutExists(id: w1.id))

        let committed = try await actor.commitBatchImport(token, selectedWorkoutID: w2.id)
        #expect(Set(committed) == Set([w1.id, w2.id]))

        let manifest = try store.loadManifest()
        #expect(manifest.workoutIDs == [w1.id, w2.id])
        #expect(manifest.selectedWorkoutID == w2.id)
        #expect(store.workoutExists(id: w1.id))
        #expect(store.workoutExists(id: w2.id))
    }

    @Test func testRollbackRemovesStaging() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w = makeWorkout()
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w, in: token)
        await actor.rollbackBatchImport(token)
        #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
        #expect(!store.workoutExists(id: w.id))
        // Staging dir cleaned
        let staging = tempDir.appendingPathComponent(".staging")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func testDuplicateIDInBatchRejected() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w = makeWorkout()
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w, in: token)
        do {
            try await actor.stageWorkout(w, in: token)
            Issue.record("expected duplicate")
        } catch let error as WorkoutLibraryStoreError {
            #expect(error == .duplicateWorkoutID(w.id))
        }
        await actor.rollbackBatchImport(token)
    }

    @Test func testStaleStagingCleanupOnLoad() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w = makeWorkout()
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(w, in: token)
        // Simulate crash: abandon batch without rollback (leave active batch?
        // recoverStaleState cleans .staging regardless)
        // Force cleanup via new actor load
        let actor2 = WorkoutLibraryStoreActor(store: store)
        _ = await actor2.loadLibrary()
        let staging = tempDir.appendingPathComponent(".staging")
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func testConcurrentBatchConflict() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        _ = try await actor.beginBatchImport()
        do {
            _ = try await actor.beginBatchImport()
            Issue.record("expected conflict")
        } catch {
            // expected
        }
    }
}
