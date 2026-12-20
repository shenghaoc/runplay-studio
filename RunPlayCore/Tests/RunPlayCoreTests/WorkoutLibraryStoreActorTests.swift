import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite final class WorkoutLibraryStoreActorTests {

    private let tempDir: URL
    private let store: FileWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreActorTests-\(UUID().uuidString)")
        store = FileWorkoutLibraryStore(rootURL: tempDir)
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

        guard case .demos(let error, let organization, let manifestPresent) = result else {
            Issue.record("Expected .demos, got \(result)")
            return
        }
        #expect(error == nil)
        #expect(organization.isEmpty)
        #expect(!manifestPresent)
    }

    @Test func testFreshLoadsKeepUnknownWorkoutAndItsOrganizationUntilCompatibilityReturns() async throws {
        let linked = makeWorkout(name: "Future snapshot")
        let neighbor = makeWorkout(name: "Readable snapshot")
        try store.saveWorkout(linked)
        try store.saveWorkout(neighbor)
        let tag = WorkoutTag(name: "Synthetic")
        let group = WorkoutRouteGroup(name: "Synthetic route", pinnedRepresentativeWorkoutID: linked.id)
        let tagAssignment = WorkoutTagAssignment(workoutID: linked.id, tagIDs: [tag.id])
        let routeAssignment = WorkoutRouteGroupAssignment(
            workoutID: linked.id, groupID: group.id
        )
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [linked.id, neighbor.id],
            selectedWorkoutID: linked.id,
            favoriteWorkoutIDs: [linked.id],
            tags: [tag],
            tagAssignments: [tagAssignment],
            routeGroups: [group],
            routeGroupAssignments: [routeAssignment]
        ))
        let url = tempDir.appendingPathComponent("workouts/\(linked.id.uuidString).json")
        let compatible = try Data(contentsOf: url)
        var json = try #require(JSONSerialization.jsonObject(with: compatible) as? [String: Any])
        json["source"] = "future-workout-source"
        let incompatible = try JSONSerialization.data(withJSONObject: json)
        try incompatible.write(to: url, options: .atomic)

        for _ in 0..<2 {
            let freshStore = FileWorkoutLibraryStore(rootURL: tempDir)
            let result = await WorkoutLibraryStoreActor(store: freshStore).loadLibrary()
            guard case .workouts(let loaded, _, let favorites, let organization, let warning) = result else {
                Issue.record("A readable neighboring workout must remain available"); return
            }
            #expect(loaded.map(\.id) == [neighbor.id])
            #expect(warning != nil)
            #expect(organization.unloadableWorkoutIDs == [linked.id])
            #expect(favorites == [linked.id])
            #expect(organization.tagAssignments == [tagAssignment])
            #expect(organization.routeGroupAssignments == [routeAssignment])
            #expect((try? Data(contentsOf: url)) == incompatible)
            let manifest = try freshStore.loadManifest()
            #expect(manifest.workoutIDs == [linked.id, neighbor.id])
            #expect(manifest.favoriteWorkoutIDs == [linked.id])
            #expect(manifest.tagAssignments == [tagAssignment])
            #expect(manifest.routeGroupAssignments == [routeAssignment])
            #expect(manifest.routeGroups.map(\.id) == [group.id])
        }

        try compatible.write(to: url, options: .atomic)
        let recovered = await WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: tempDir)).loadLibrary()
        guard case .workouts(let loaded, _, let favorites, let organization, let warning) = recovered else {
            Issue.record("The restored workout must load"); return
        }
        #expect(loaded.map(\.id) == [linked.id, neighbor.id])
        #expect(favorites == [linked.id])
        #expect(organization.tagAssignments == [tagAssignment])
        #expect(organization.routeGroupAssignments == [routeAssignment])
        #expect(warning == nil)
    }

    @Test func testSnapshotRewriteRefusesUnknownNestedFields() async throws {
        let workout = makeWorkout(name: "Forward-readable")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: [workout.id]))
        let url = tempDir.appendingPathComponent("workouts/\(workout.id.uuidString).json")
        let contents = try Data(contentsOf: url)
        var json = try #require(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        var metadata = try #require(json["metadata"] as? [String: Any])
        metadata["futureData"] = ["note": "preserve", "unknownNull": NSNull()]
        json["metadata"] = metadata
        let original = try JSONSerialization.data(withJSONObject: json)
        try original.write(to: url, options: .atomic)

        let result = await WorkoutLibraryStoreActor(store: store).loadLibrary()
        guard case .workouts(let loaded, _, _, _, let warning) = result else {
            Issue.record("The recognized fields remain readable"); return
        }
        #expect(loaded.map(\.id) == [workout.id])
        #expect(warning == nil)
        #expect(try Data(contentsOf: url) == original)
        #expect(throws: (any Error).self) {
            try store.saveWorkout(workout)
        }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func testReadFailureKeepsReferenceAndOnlyStagedDebrisIsCleaned() async throws {
        let workout = makeWorkout()
        let orphan = makeWorkout()
        try store.saveWorkout(workout)
        try store.saveWorkout(orphan)
        let manifest = WorkoutLibraryManifest(workoutIDs: [workout.id], favoriteWorkoutIDs: [workout.id])
        try store.saveManifest(manifest)
        let debrisBatch = UUID()
        try store.stageWorkout(makeWorkout(), batchID: debrisBatch)
        let staging = tempDir.appendingPathComponent(".staging/\(debrisBatch.uuidString)")
        let protected = tempDir.appendingPathComponent("workouts/\(workout.id.uuidString).json")
        let original = try Data(contentsOf: protected)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: protected.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: protected.path)
        }
        let error = #expect(throws: (any Error).self) {
            try store.loadWorkout(id: workout.id)
        }
        if let error {
            #expect((error as? WorkoutLibraryError) == nil, "Read failures must not masquerade as corrupt data")
            #expect((error as NSError).domain == NSCocoaErrorDomain)
            #expect((error as NSError).code == NSFileReadNoPermissionError)
        }

        for _ in 0..<2 {
            let freshStore = FileWorkoutLibraryStore(rootURL: tempDir)
            let result = await WorkoutLibraryStoreActor(store: freshStore).loadLibrary()
            guard case .demos(let warning, let organization, let manifestPresent) = result else {
                Issue.record("No readable persisted workouts"); return
            }
            #expect(warning != nil)
            #expect(manifestPresent)
            #expect(organization.unloadableWorkoutIDs == [workout.id])
            #expect(try freshStore.loadManifest() == manifest)
            #expect(freshStore.workoutExists(id: orphan.id))
            #expect(!FileManager.default.fileExists(atPath: staging.path))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: protected.path)
        #expect(try Data(contentsOf: protected) == original)
    }





    @Test func testCurrentSnapshotLoadsWithoutRewrite() async throws {
        let current = makeWorkout(name: "Already Current")
        let rewriteFailingStore = WriteFailingStore(workout: current)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: rewriteFailingStore)

        let result = await actor.loadLibrary()

        guard case .workouts(let loaded, let selectedID, _, _, let warning) = result else {
            Issue.record("Expected current workout, got \(result)")
            return
        }
        #expect(loaded == [WorkoutSummary(current)])
        #expect(selectedID == current.id)
        #expect(warning == nil)
        #expect(rewriteFailingStore.saveWorkoutCallCount == 0)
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

        let manifest = try store.loadManifest()
        let count = manifest.workoutIDs.filter { $0 == workout.id }.count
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
        #expect(!store.workoutExists(id: workout.id))
        let error = #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
        if let error {
            if case WorkoutLibraryError.manifestMissing = error {} else {
                Issue.record("Expected manifestMissing, got \(error)")
            }
        }
    }

    // MARK: - Add Rollback On Manifest Failure

    @Test func testAddRollbackOnManifestFailure() async throws {
        let failingStore = ManifestFailingStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: failingStore)
        let workout = makeWorkout(name: "Rollback")

        do {
            try await actor.addWorkout(workout, select: true)
            Issue.record("Expected error")
        } catch {
            // Expected: manifest write failed
        }

        // Verify the rollback path was triggered: saveManifest was called,
        // and deleteWorkout was called to clean up the saved workout file.
        #expect(failingStore.saveManifestCallCount > 0)
        #expect(failingStore.deletedWorkoutIDs == [workout.id])
    }

    // MARK: - Add Propagates Non-Manifest-Missing Errors

    @Test func testAddPropagatesManifestCorruptedError() async throws {
        let corruptedStore = ManifestCorruptedStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: corruptedStore)
        let workout = makeWorkout(name: "Corrupted")

        do {
            try await actor.addWorkout(workout, select: true)
            Issue.record("Expected manifestCorrupted error")
        } catch let error as WorkoutLibraryError {
            if case .manifestCorrupted = error {
                // Expected
            } else {
                Issue.record("Expected manifestCorrupted, got \(error)")
            }
        }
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

        let manifest = try store.loadManifest()
        #expect(manifest.workoutIDs == [w2.id])
        #expect(manifest.selectedWorkoutID == w2.id)
        #expect(!store.workoutExists(id: w1.id))
    }

    // MARK: - Delete Manifest Failure Leaves Workout Intact

    @Test func testDeleteManifestFailureLeavesWorkoutIntact() async throws {
        // First, save a workout using a real store.
        let workout = makeWorkout(name: "Keep")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))

        // Now wrap in a failing store that fails on saveManifest.
        let failingStore = ManifestFailingOnDeleteStore(originalManifest:
            WorkoutLibraryManifest(workoutIDs: [workout.id], selectedWorkoutID: workout.id)
        )
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: failingStore)

        do {
            try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
            Issue.record("Expected error")
        } catch {
            // Expected: manifest save failed
        }

        // Workout file should still exist (we used the real store for writes).
        #expect(store.workoutExists(id: workout.id))
    }

    // MARK: - Orphaned File Policy

    @Test func testOrphanedFileThrowsError() async throws {
        let workout = makeWorkout(name: "Orphan")
        let fileFailingStore = FileDeleteFailingStore(workout: workout)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: fileFailingStore)

        // Save workout file via real store first.
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))

        // Use the file-failing store which commits manifest but fails file delete.
        do {
            try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
            Issue.record("Expected orphanedFile error")
        } catch let error as WorkoutLibraryStoreError {
            if case .orphanedFile = error {
                // Expected
            } else {
                Issue.record("Expected orphanedFile, got \(error)")
            }
        }
    }

    // MARK: - Rapid Selection Preserves Newest

    @Test func testRapidSelectionPreservesNewest() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let ids = (0..<5).map { _ in UUID() }
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: ids))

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

        let manifest = try store.loadManifest()
        #expect(manifest.selectedWorkoutID == newest)
    }

    // MARK: - Corrupt Manifest Not Overwritten

    @Test func testCorruptManifestNotOverwritten() async throws {
        try store.ensureDirectoriesExist()
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try "{bad json".data(using: .utf8)!.write(to: manifestURL)

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()

        guard case .demos(let error, _, _) = result else {
            Issue.record("Expected .demos for corrupt manifest")
            return
        }
        #expect(error != nil)
        #expect(error!.contains("Failed to load library"))

        // Verify the corrupt manifest was NOT overwritten.
        let rawData = try Data(contentsOf: manifestURL)
        let rawString = String(data: rawData, encoding: .utf8)!
        #expect(rawString.contains("bad json"), "Corrupt manifest should not be overwritten")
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

    // MARK: - Not-In-Manifest Delete Returns Correctly

    @Test func testDeleteNonexistentWorkoutReturnsNotInManifest() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: []))

        let result = try await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        #expect(result == .notInManifest)
    }

    @Test func testDeleteWithNoManifestReturnsNotInManifest() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let result = try? await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        #expect(result == .notInManifest)
    }

    // MARK: - Favourites & Metadata

    @Test func testSetFavoritePersistsAndIsIdempotent() async throws {
        let workout = makeWorkout(name: "Fav")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        try await actor.setFavorite(true, workoutID: workout.id)
        try await actor.setFavorite(true, workoutID: workout.id)

        let manifest = try store.loadManifest()
        #expect(manifest.favoriteWorkoutIDs == [workout.id])

        try await actor.setFavorite(false, workoutID: workout.id)
        let cleared = try store.loadManifest()
        #expect(cleared.favoriteWorkoutIDs.isEmpty)
    }

    @Test func testSetFavoriteMissingIDThrows() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        do {
            try await actor.setFavorite(true, workoutID: UUID())
            Issue.record("Expected error")
        } catch let error as WorkoutLibraryStoreError {
            guard case .workoutNotInLibrary = error else {
                Issue.record("Unexpected \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected \(error)")
        }
    }

    @Test func testDeleteRemovesFavorite() async throws {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        try await actor.setFavorite(true, workoutID: workout.id)
        _ = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        let manifest = try store.loadManifest()
        #expect(manifest.favoriteWorkoutIDs.isEmpty)
        #expect(manifest.workoutIDs.isEmpty)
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

        let manifest = try store.loadManifest()
        #expect(manifest.favoriteWorkoutIDs.contains(existing.id))
        #expect(!manifest.favoriteWorkoutIDs.contains(staged.id))
        #expect(manifest.workoutIDs == [existing.id, staged.id])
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

    @Test func testUpdateMetadataRejectsNUL() async {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        do {
            try await actor.addWorkout(workout, select: true)
            _ = try await actor.updateWorkoutMetadata(
                workoutID: workout.id,
                name: "bad\0name",
                notes: nil
            )
            Issue.record("Expected invalid metadata")
        } catch let error as WorkoutLibraryStoreError {
            guard case .invalidMetadata = error else {
                Issue.record("Unexpected \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected \(error)")
        }
    }

    @Test func testLoadLibraryRepairsAndPersistsMissingFavoriteIDs() async throws {
        let workout = makeWorkout()
        try store.saveWorkout(workout)
        try store.ensureDirectoriesExist()
        let missingFavoriteID = UUID()
        let raw = """
        {"workoutIDs":["\(workout.id.uuidString)"],"selectedWorkoutID":"\(workout.id.uuidString)","favoriteWorkoutIDs":["\(workout.id.uuidString)","\(missingFavoriteID.uuidString)"],"tags":[],"tagAssignments":[],"smartCollections":[],"routeGroups":[],"routeGroupAssignments":[]}
        """
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try Data(raw.utf8).write(to: manifestURL)

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()
        guard case .workouts(_, _, let favorites, _, _) = result else {
            Issue.record("Expected workouts")
            return
        }
        #expect(favorites == [workout.id])
        let persisted = try JSONDecoder().decode(
            WorkoutLibraryManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        #expect(persisted.favoriteWorkoutIDs == [workout.id])
    }

    @Test func testLoadLibraryRepairsFavoritesInEmptyManifest() async throws {
        try store.ensureDirectoriesExist()
        let missingFavoriteID = UUID()
        let raw = """
        {"workoutIDs":[],"favoriteWorkoutIDs":["\(missingFavoriteID.uuidString)"],"tags":[],"tagAssignments":[],"smartCollections":[],"routeGroups":[],"routeGroupAssignments":[]}
        """
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try Data(raw.utf8).write(to: manifestURL)

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()
        guard case .demos(let warning, let organization, let manifestPresent) = result else {
            Issue.record("Expected demos")
            return
        }
        #expect(warning == nil)
        #expect(manifestPresent)
        #expect(organization.tagAssignments.isEmpty)

        let persisted = try JSONDecoder().decode(
            WorkoutLibraryManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        #expect(persisted.favoriteWorkoutIDs.isEmpty)
    }

    @Test func testEmptyLibraryPreservesTagsAndSmartCollections() async throws {
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [tag.id], match: .any))
            )
        )
        try store.saveManifest(
            WorkoutLibraryManifest(
                workoutIDs: [],
                tags: [tag],
                tagAssignments: [WorkoutTagAssignment(workoutID: UUID(), tagIDs: [tag.id])],
                smartCollections: [collection]
            )
        )

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()
        guard case .demos(let warning, let organization, let manifestPresent) = result else {
            Issue.record("Expected demos for empty library, got \(result)")
            return
        }
        #expect(warning == nil)
        #expect(manifestPresent)
        #expect(organization.tags.map(\.id) == [tag.id])
        // Assignments for missing workouts are dropped; the tag definition remains.
        #expect(organization.tagAssignments.isEmpty)
        #expect(organization.smartCollections.map(\.id) == [collection.id])
        // Collection still references an existing tag ID — keep the filter.
        if case .selected(let ids, .any) = organization.smartCollections[0].query.filter.tags {
            #expect(ids == [tag.id])
        } else {
            Issue.record("Expected preserved selected tag filter, got \(organization.smartCollections[0].query.filter.tags)")
        }

        let persisted = try store.loadManifest()
        #expect(persisted.tags.map(\.id) == [tag.id])
        #expect(persisted.tagAssignments.isEmpty)
        #expect(persisted.smartCollections.count == 1)
    }

    // MARK: - Persistence-only store

    @Test func testPersistenceOnlyStoreLoadsSavesAndDeletes() async throws {
        let persistenceOnly = PersistenceOnlyStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: persistenceOnly)
        let workout = makeWorkout(name: "Persistence only")

        try await actor.addWorkout(workout, select: true)
        #expect(persistenceOnly.workoutExists(id: workout.id))
        #expect(try persistenceOnly.loadManifest().workoutIDs == [workout.id])

        let result = await actor.loadLibrary()
        guard case .workouts(let loaded, let selectedID, _, _, _) = result else {
            Issue.record("Expected .workouts, got \(result)")
            return
        }
        #expect(loaded.map(\.id) == [workout.id])
        #expect(selectedID == workout.id)

        let deleted = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        #expect(deleted == .deletedSelected)
        #expect(!persistenceOnly.workoutExists(id: workout.id))
        #expect(try persistenceOnly.loadManifest().workoutIDs == [])
    }

    @Test func testPersistenceOnlyStoreRefusesBatchStagingWithTheStoreError() async throws {
        let persistenceOnly = PersistenceOnlyStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: persistenceOnly)
        let token = try await actor.beginBatchImport()

        do {
            try await actor.stageWorkout(makeWorkout(), in: token)
            Issue.record("Expected the staging refusal")
        } catch let error as WorkoutLibraryError {
            // The error that the unsplit protocol's default stageWorkout threw.
            #expect(error == .writeFailed(coreLocalized("Batch staging is not supported by this store")))
        }

        await actor.rollbackBatchImport(token)
        let active = await actor.hasActiveBatch
        #expect(!active)
        let error = #expect(throws: (any Error).self) {
            try persistenceOnly.loadManifest()
        }
        if let error {
            if case WorkoutLibraryError.manifestMissing = error {} else {
                Issue.record("Expected manifestMissing, got \(error)")
            }
        }
    }
}

// MARK: - Test Fakes

/// Store that fails on saveManifest to test rollback behavior.
private final class ManifestFailingStore: WorkoutLibraryStoring, Sendable {
    private struct State {
        var saveManifestCallCount = 0
        var deletedWorkoutIDs: [UUID] = []
    }

    private let state = Mutex(State())

    var saveManifestCallCount: Int {
        state.withLock { $0.saveManifestCallCount }
    }

    var deletedWorkoutIDs: [UUID] {
        state.withLock { $0.deletedWorkoutIDs }
    }

    func loadManifest() throws -> WorkoutLibraryManifest {
        WorkoutLibraryManifest()
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        state.withLock { $0.saveManifestCallCount += 1 }
        throw WorkoutLibraryError.writeFailed("simulated manifest failure")
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        throw WorkoutLibraryError.workoutFileMissing(id)
    }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {
        state.withLock { $0.deletedWorkoutIDs.append(id) }
    }

    func workoutExists(id: UUID) -> Bool { false }
}

/// Store that fails on saveManifest only during delete (for delete-failure tests).
private final class ManifestFailingOnDeleteStore: WorkoutLibraryStoring, Sendable {
    private let originalManifest: WorkoutLibraryManifest

    init(originalManifest: WorkoutLibraryManifest) {
        self.originalManifest = originalManifest
    }

    func loadManifest() throws -> WorkoutLibraryManifest {
        originalManifest
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        throw WorkoutLibraryError.writeFailed("simulated manifest failure on delete")
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        throw WorkoutLibraryError.workoutFileMissing(id)
    }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {}

    func workoutExists(id: UUID) -> Bool { true }
}

/// Store that commits manifest but fails on file deletion (orphaned file scenario).
private final class FileDeleteFailingStore: WorkoutLibraryStoring, Sendable {
    private let manifest: Mutex<WorkoutLibraryManifest>
    private let workout: RunWorkout

    init(workout: RunWorkout) {
        self.workout = workout
        self.manifest = Mutex(WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        ))
    }

    func loadManifest() throws -> WorkoutLibraryManifest { manifest.withLock { $0 } }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        self.manifest.withLock { $0 = manifest }
    }

    func loadWorkout(id: UUID) throws -> RunWorkout { workout }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {
        throw WorkoutLibraryError.writeFailed("simulated file deletion failure")
    }

    func workoutExists(id: UUID) -> Bool { id == workout.id }
}

/// Store that always returns manifestCorrupted from loadManifest.
private final class ManifestCorruptedStore: WorkoutLibraryStoring, Sendable {
    func loadManifest() throws -> WorkoutLibraryManifest {
        throw WorkoutLibraryError.manifestCorrupted("simulated corruption")
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {}

    func loadWorkout(id: UUID) throws -> RunWorkout {
        throw WorkoutLibraryError.workoutFileMissing(id)
    }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {}

    func workoutExists(id: UUID) -> Bool { false }
}

private final class WriteFailingStore: WorkoutLibraryStoring, Sendable {
    private struct State {
        var manifest: WorkoutLibraryManifest
        var saveWorkoutCallCount = 0
    }

    let storedWorkout: RunWorkout
    private let state: Mutex<State>

    var saveWorkoutCallCount: Int {
        state.withLock { $0.saveWorkoutCallCount }
    }

    init(workout: RunWorkout) {
        storedWorkout = workout
        state = Mutex(State(manifest: WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        )))
    }

    func loadManifest() throws -> WorkoutLibraryManifest { state.withLock { $0.manifest } }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        state.withLock { $0.manifest = manifest }
    }

    func loadWorkout(id: UUID) throws -> RunWorkout { storedWorkout }

    func saveWorkout(_ workout: RunWorkout) throws {
        state.withLock { $0.saveWorkoutCallCount += 1 }
        throw WorkoutLibraryError.writeFailed("simulated write failure")
    }

    func deleteWorkout(id: UUID) throws {}

    func workoutExists(id: UUID) -> Bool { id == storedWorkout.id }
}

/// A store with the persistence role alone: a package consumer's store that
/// never adopted `WorkoutBatchStaging`.
private final class PersistenceOnlyStore: WorkoutLibraryPersisting, Sendable {
    private struct State {
        var manifest: WorkoutLibraryManifest?
        var workouts: [UUID: RunWorkout] = [:]
    }

    private let state = Mutex(State())

    func loadManifest() throws -> WorkoutLibraryManifest {
        try state.withLock { state in
            guard let manifest = state.manifest else {
                throw WorkoutLibraryError.manifestMissing("no manifest")
            }
            return manifest
        }
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        state.withLock { $0.manifest = manifest }
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        try state.withLock { state in
            guard let workout = state.workouts[id] else {
                throw WorkoutLibraryError.workoutFileMissing(id)
            }
            return workout
        }
    }

    func saveWorkout(_ workout: RunWorkout) throws {
        state.withLock { $0.workouts[workout.id] = workout }
    }

    func deleteWorkout(id: UUID) throws {
        state.withLock { $0.workouts[id] = nil }
    }

    func workoutExists(id: UUID) -> Bool {
        state.withLock { $0.workouts[id] != nil }
    }
}
