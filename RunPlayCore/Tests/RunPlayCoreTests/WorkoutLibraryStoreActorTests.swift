import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite final class WorkoutLibraryStoreActorTests {

    private let tempDir: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreActorTests-\(UUID().uuidString)")
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeWorkout(
        id: UUID = UUID(),
        name: String = "Test Run",
        pointCount: Int = 11
    ) -> RunWorkout {
        var points: [RoutePoint] = []
        for i in 0..<pointCount {
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 100),
                latitude: 37.0 + Double(i) * 0.0001,
                longitude: -122.0 + Double(i) * 0.0001,
                altitudeMeters: 100 + Double(i),
                distanceFromStartMeters: 500 * Double(i),
                elapsedSeconds: 180 * Double(i)
            ))
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 5000, totalElapsedSeconds: 1800)
        )
    }

    // MARK: - Load Library

    @Test func testLoadLibraryFromEmptyReturnsDemos() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()

        guard case .demos(let error, let organization, let libraryExists) = result else {
            Issue.record("Expected .demos, got \(result)")
            return
        }
        #expect(error == nil)
        #expect(organization.isEmpty)
        #expect(!libraryExists)
    }

    /// The list comes from the run rows alone: it is complete when no run's
    /// data can be read.
    @Test func testListLoadingNeverTouchesTheRunData() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workouts = (0..<3).map { makeWorkout(name: "Run \($0)") }
        for workout in workouts {
            try await actor.addWorkout(workout, select: true)
        }
        try store.damageData(of: workouts[0].id)
        try store.removeData(of: workouts[1].id)
        try store.removeData(of: workouts[2].id)

        let reopened = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir))
        guard case .workouts(let loaded, let selectedID, _, _, let warning) = await reopened.loadLibrary() else {
            Issue.record("Expected .workouts"); return
        }
        #expect(loaded == workouts.map(WorkoutSummary.init))
        #expect(selectedID == workouts[2].id)
        #expect(warning == nil)
    }

    /// A damaged run keeps its place and organization, and opening it fails
    /// alone.
    @Test func testDamagedRunStaysListedAndOpeningItFails() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let damaged = makeWorkout(name: "Damaged")
        let neighbor = makeWorkout(name: "Neighbor")
        try await actor.addWorkout(damaged, select: true)
        try await actor.addWorkout(neighbor, select: false)
        try await actor.setFavorite(true, workoutID: damaged.id)
        let tag = try await actor.createTag(name: "Synthetic", color: .red)
        try await actor.setTags([tag.id], forWorkoutID: damaged.id)
        let before = try store.savedState()
        try store.damageData(of: damaged.id)

        guard case .workouts(let loaded, _, let favorites, let organization, _) = await actor.loadLibrary() else {
            Issue.record("Expected .workouts"); return
        }
        #expect(loaded.map(\.id) == [damaged.id, neighbor.id])
        #expect(favorites == [damaged.id])
        #expect(organization.tagAssignments.map(\.workoutID) == [damaged.id])

        let error = await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.loadWorkout(id: damaged.id)
        }
        guard let error, case .workoutCorrupted(damaged.id, _) = error else {
            Issue.record("Expected workoutCorrupted, got \(String(describing: error))"); return
        }
        #expect(try await actor.loadWorkout(id: neighbor.id) == neighbor)
        #expect(try store.savedState() == before)
    }

    /// Data that carries another run's ID must not be opened or fed to a pass.
    @Test func testDataOfAnotherRunFailsToOpenAndFailsInAPass() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        var valid = makeWorkout(name: "Valid")
        valid.personalRecords = WorkoutPersonalRecords(windows: [])
        let swapped = makeWorkout(name: "Swapped")
        try await actor.addWorkout(valid, select: true)
        try await actor.addWorkout(swapped, select: false)
        let foreign = try JSONEncoder().encode(valid)
        try store.damageData(of: swapped.id, with: foreign)

        let error = await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.loadWorkout(id: swapped.id)
        }
        guard let error, case .workoutCorrupted(swapped.id, _) = error else {
            Issue.record("Expected workoutCorrupted, got \(String(describing: error))"); return
        }
        let result = await actor.backfillPersonalRecords()
        #expect(result.failedCount == 1)
        #expect(result.skippedCount == 1)
        #expect(result.computedCount == 0)
        #expect(try store.loadWorkout(id: valid.id) == valid)
    }

    /// A library pass holds the actor. Opening a run must not wait for it.
    @Test func testARunOpensDuringALibraryPass() async throws {
        // The pass blocks one worker thread. Opening the run needs another.
        if ProcessInfo.processInfo.activeProcessorCount < 2 {
            try Test.cancel("needs two worker threads")
        }
        let actor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout()
        try await actor.addWorkout(workout, select: true)
        let (started, start) = AsyncStream<Void>.makeStream()
        let opened = DispatchSemaphore(value: 0)
        let openedInTime = Mutex<Bool?>(nil)

        async let pass = actor.backfillPersonalRecords { _ in
            // Only the first update waits.
            guard openedInTime.withLock({ $0 }) == nil else { return }
            start.yield()
            let result = opened.wait(timeout: .now() + 60)
            openedInTime.withLock { $0 = result == .success }
        }
        for await _ in started { break }
        let loaded = try await actor.loadWorkout(id: workout.id)
        opened.signal()
        _ = await pass

        #expect(loaded.routePoints == workout.routePoints)
        #expect(openedInTime.withLock { $0 } == true)
    }

    // MARK: - Concurrent Additions Preserve All IDs

    @Test func testConcurrentAdditionsPreserveAllIDs() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workouts = (0..<10).map { makeWorkout(name: "Run \($0)") }

        // Add all workouts concurrently.
        await withTaskGroup(of: Void.self) { group in
            for workout in workouts {
                group.addTask {
                    try? await actor.addWorkout(workout, select: false)
                }
            }
        }

        let result = await actor.loadLibrary()
        guard case .workouts(let loaded, _, _, _, _) = result else {
            Issue.record("Expected .workouts")
            return
        }

        let loadedIDs = Set(loaded.map(\.id))
        let expectedIDs = Set(workouts.map(\.id))
        #expect(loadedIDs == expectedIDs, "All workout IDs should be preserved after concurrent adds")
    }

    // MARK: - Duplicate Add Is Idempotent

    @Test func testDuplicateAddIsIdempotent() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout(name: "Duplicate")

        try await actor.addWorkout(workout, select: true)
        try await actor.addWorkout(workout, select: true) // second add

        let state = try store.savedState()
        let count = state.workoutIDs.filter { $0 == workout.id }.count
        #expect(count == 1, "Duplicate ID should appear exactly once")
    }

    @Test func testCancellationBeforeAddWorkoutPersistsNothing() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout(name: "Cancelled")

        let wasCancelled = await Task { () -> Bool in
            withUnsafeCurrentTask { task in
                task?.cancel()
            }
            do {
                try await actor.addWorkout(workout, select: true)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }.value

        #expect(wasCancelled)
        #expect(!store.hasData(for: workout.id))
        #expect(try store.loadState() == nil)
    }

    // MARK: - Failed saves

    /// A store at the same place whose saves fail.
    private func failingStore() -> SwiftDataWorkoutLibraryStore {
        SwiftDataWorkoutLibraryStore(rootURL: tempDir) {
            throw WorkoutLibraryError.writeFailed("simulated")
        }
    }

    @Test func testFailedAddLeavesNothing() async throws {
        let actor = WorkoutLibraryStoreActor(store: failingStore())
        let workout = makeWorkout(name: "Failed")

        await #expect(throws: WorkoutLibraryError.writeFailed("simulated")) {
            try await actor.addWorkout(workout, select: true)
        }

        #expect(try store.loadState() == nil)
        #expect(!store.hasData(for: workout.id))
    }

    @Test func testFailedEditsAndDeleteLeaveTheOldData() async throws {
        let workout = makeWorkout(name: "Keep")
        let before = WorkoutLibraryState(workoutIDs: [workout.id], selectedWorkoutID: workout.id)
        try store.save(before, writing: [workout])
        let actor = WorkoutLibraryStoreActor(store: failingStore())

        await #expect(throws: WorkoutLibraryError.self) {
            try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        }
        await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.updateWorkoutMetadata(workoutID: workout.id, name: "Lost", notes: nil)
        }
        await #expect(throws: WorkoutLibraryError.self) {
            try await actor.setFavorite(true, workoutID: workout.id)
        }
        await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.createTag(name: "Lost", color: .red)
        }

        let reopened = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        let library = try #require(try reopened.loadLibrary())
        #expect(library.state == before)
        #expect(library.summaries == [WorkoutSummary(workout)])
        #expect(try reopened.loadWorkout(id: workout.id) == workout)
    }

    // MARK: - Delete Transaction Success

    @Test func testDeleteTransactionSuccess() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")

        try await actor.addWorkout(w1, select: true)
        try await actor.addWorkout(w2, select: false)

        let result = try await actor.deleteWorkout(id: w1.id, newSelectedID: w2.id)
        #expect(result == .deletedSelected)

        let state = try store.savedState()
        #expect(state.workoutIDs == [w2.id])
        #expect(state.selectedWorkoutID == w2.id)
        #expect(!store.hasData(for: w1.id))
    }

    // MARK: - Rapid Selection Preserves Newest

    @Test func testRapidSelectionPreservesNewest() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workouts = (0..<5).map { makeWorkout(name: "Run \($0)") }
        let ids = workouts.map(\.id)
        try store.save(WorkoutLibraryState(workoutIDs: ids), writing: workouts)

        // Fire rapid selection changes, in no fixed order.
        let earlier = Array(ids.dropLast())
        let newest = ids[ids.count - 1]
        await withTaskGroup(of: Void.self) { group in
            for id in earlier {
                group.addTask {
                    try? await actor.setSelectedWorkoutID(id)
                }
            }
        }
        // The newest selection starts after all the others ended, so it wins.
        try await actor.setSelectedWorkoutID(newest)

        let state = try store.savedState()
        #expect(state.selectedWorkoutID == newest)
    }

    // MARK: - Unreadable library

    /// The file is reported and left as it is, and a later write cannot
    /// replace it with an empty library either.
    @Test func testUnopenableLibraryIsReportedAndLeftAlone() async throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("Library.store")
        let garbage = Data(repeating: 0x5A, count: 8_192)
        try garbage.write(to: url)

        let actor = WorkoutLibraryStoreActor(store: store)
        guard case .demos(let warning, _, _) = await actor.loadLibrary() else {
            Issue.record("Expected .demos"); return
        }
        #expect(warning?.contains("Failed to load library") == true)
        let error = await #expect(throws: WorkoutLibraryError.self) {
            try await actor.addWorkout(makeWorkout(), select: true)
        }
        guard let error, case .libraryUnreadable = error else {
            Issue.record("Expected libraryUnreadable, got \(String(describing: error))"); return
        }
        await actor.recoverStaleState()

        #expect(try Data(contentsOf: url) == garbage)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tempDir.path) == ["Library.store"])
    }

    // MARK: - Store Operations Serialize

    @Test func testStoreOperationsSerialize() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workouts = (0..<20).map { makeWorkout(name: "Serial \($0)") }

        // Interleave adds and deletes.
        for workout in workouts.prefix(10) {
            try await actor.addWorkout(workout, select: false)
        }
        // Nothing is selected, so each delete is of a non-selected workout.
        for workout in workouts.prefix(5) {
            let deleted = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
            #expect(deleted == .deletedNonSelected)
        }
        for workout in workouts.suffix(10) {
            try await actor.addWorkout(workout, select: false)
        }

        let result = await actor.loadLibrary()
        guard case .workouts(let loaded, _, _, _, _) = result else {
            Issue.record("Expected .workouts")
            return
        }

        // Should have workouts 5..19 (first 5 deleted, 5..9 kept, 10..19 added).
        #expect(loaded.count == 15)
    }

    // MARK: - Not-In-Library Delete Returns Correctly

    @Test func testDeleteNonexistentWorkoutReturnsNotInLibrary() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        try store.save(WorkoutLibraryState(workoutIDs: []))

        let result = try await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        #expect(result == .notInLibrary)
    }

    @Test func testDeleteFromAnUnsavedLibraryReturnsNotInLibrary() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let result = try? await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        #expect(result == .notInLibrary)
    }

    // MARK: - Favourites & Metadata

    @Test func testSetFavoritePersistsAndIsIdempotent() async throws {
        let workout = makeWorkout(name: "Fav")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        try await actor.setFavorite(true, workoutID: workout.id)
        try await actor.setFavorite(true, workoutID: workout.id)

        let state = try store.savedState()
        #expect(state.favoriteWorkoutIDs == [workout.id])

        try await actor.setFavorite(false, workoutID: workout.id)
        let cleared = try store.savedState()
        #expect(cleared.favoriteWorkoutIDs.isEmpty)
    }

    @Test func testSetFavoriteMissingIDThrows() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let error = await #expect(throws: WorkoutLibraryStoreError.self) {
            try await actor.setFavorite(true, workoutID: UUID())
        }
        guard let error, case .workoutNotInLibrary = error else {
            Issue.record("Unexpected \(String(describing: error))")
            return
        }
    }

    @Test func testDeleteRemovesFavorite() async throws {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        try await actor.setFavorite(true, workoutID: workout.id)
        _ = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        let state = try store.savedState()
        #expect(state.favoriteWorkoutIDs.isEmpty)
        #expect(state.workoutIDs.isEmpty)
    }

    @Test func testBatchImportPreservesFavorites() async throws {
        let existing = makeWorkout(name: "Existing")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(existing, select: true)
        try await actor.setFavorite(true, workoutID: existing.id)

        let staged = makeWorkout(name: "Staged")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(staged, in: token)
        _ = try await actor.commitBatchImport(token, selectedWorkoutID: staged.id)

        let state = try store.savedState()
        #expect(state.favoriteWorkoutIDs.contains(existing.id))
        #expect(!state.favoriteWorkoutIDs.contains(staged.id))
        #expect(state.workoutIDs == [existing.id, staged.id])
    }

    @Test func testUpdateMetadataNameAndNotes() async throws {
        let workout = makeWorkout(name: "Original")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        let updated = try await actor.updateWorkoutMetadata(
            workoutID: workout.id,
            name: "  Renamed  ",
            notes: "Personal note"
        )
        #expect(updated.metadata.name == "Renamed")
        #expect(updated.metadata.notes == "Personal note")
        #expect(updated.id == workout.id)
        #expect(updated.routePoints.count == workout.routePoints.count)

        let loaded = try store.loadWorkout(id: workout.id)
        #expect(loaded.metadata.name == "Renamed")
        #expect(loaded.metadata.notes == "Personal note")
    }

    @Test func testUpdateMetadataClearNameRestoresNil() async throws {
        let workout = makeWorkout(name: "Named")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        let updated = try await actor.updateWorkoutMetadata(
            workoutID: workout.id,
            name: "   ",
            notes: nil
        )
        #expect(updated.metadata.name == nil)
    }

    @Test func testUpdateMetadataWithoutAPolicyKeepsTheText() async throws {
        let workout = makeWorkout(name: "Original")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        let longName = " " + String(repeating: "a", count: 300)

        _ = try await actor.updateWorkoutMetadata(workoutID: workout.id, name: longName, notes: nil, policy: nil)

        #expect(try store.loadWorkout(id: workout.id).metadata.name == longName)
    }

    /// An import can store a name over the limit for typed names.
    @Test func testAnUnchangedLongNameDoesNotStopAnEditOfTheNotes() async throws {
        let longName = String(repeating: "a", count: 300)
        let workout = makeWorkout(name: longName)
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        _ = try await actor.updateWorkoutMetadata(workoutID: workout.id, name: longName, notes: " Windy ")

        let saved = try store.loadWorkout(id: workout.id).metadata
        #expect(saved.name == longName)
        #expect(saved.notes == "Windy")
        await #expect(throws: WorkoutLibraryStoreError.self) {
            _ = try await actor.updateWorkoutMetadata(workoutID: workout.id, name: longName + "b", notes: "Windy")
        }
    }

    /// One run that cannot take its tags stops the change of the others.
    @Test func testSetTagsOfSeveralRunsIsAllOrNothing() async throws {
        let first = makeWorkout(name: "First")
        let second = makeWorkout(name: "Second")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(first, select: true)
        try await actor.addWorkout(second, select: false)
        let race = try await actor.createTag(name: "Race", color: .red)
        let hills = try await actor.createTag(name: "Hills", color: .green)

        try await actor.setTags([first.id: [race.id], second.id: [hills.id]])
        let saved = try #require(try store.loadState())
        #expect(saved.tagIDs(forWorkoutID: first.id) == [race.id])
        #expect(saved.tagIDs(forWorkoutID: second.id) == [hills.id])

        await #expect(throws: WorkoutLibraryStoreError.self) {
            try await actor.setTags([first.id: [], second.id: [UUID()]])
        }
        let unchanged = try #require(try store.loadState())
        #expect(unchanged.tagIDs(forWorkoutID: first.id) == [race.id])
        #expect(unchanged.tagIDs(forWorkoutID: second.id) == [hills.id])
    }

    @Test func testUpdateMetadataRejectsNUL() async {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        let error = await #expect(throws: WorkoutLibraryStoreError.self) {
            try await actor.addWorkout(workout, select: true)
            _ = try await actor.updateWorkoutMetadata(
                workoutID: workout.id,
                name: "bad\0name",
                notes: nil
            )
        }
        guard let error, case .invalidMetadata = error else {
            Issue.record("Unexpected \(String(describing: error))")
            return
        }
    }

    @Test func testEmptyLibraryPreservesTagsAndSmartCollections() async throws {
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [tag.id], match: .any))
            )
        )
        try store.save(
            WorkoutLibraryState(
                workoutIDs: [],
                tags: [tag],
                smartCollections: [collection]
            )
        )

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()
        guard case .demos(let warning, let organization, let libraryExists) = result else {
            Issue.record("Expected demos for empty library, got \(result)")
            return
        }
        #expect(warning == nil)
        #expect(libraryExists)
        #expect(organization.tags.map(\.id) == [tag.id])
        #expect(organization.tagAssignments.isEmpty)
        #expect(organization.smartCollections.map(\.id) == [collection.id])
        // Collection still references an existing tag ID — keep the filter.
        if case .selected(let ids, .any) = organization.smartCollections[0].query.filter.tags {
            #expect(ids == [tag.id])
        } else {
            Issue.record("Expected preserved selected tag filter, got \(organization.smartCollections[0].query.filter.tags)")
        }

        let persisted = try store.savedState()
        #expect(persisted.tags.map(\.id) == [tag.id])
        #expect(persisted.smartCollections.count == 1)
    }

}
