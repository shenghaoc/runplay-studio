import XCTest
@testable import RunPlayCore

final class WorkoutLibraryStoreActorTests: XCTestCase {

    private var tempDir: URL!
    private var store: FileWorkoutLibraryStore!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreActorTests-\(UUID().uuidString)")
        store = FileWorkoutLibraryStore(rootURL: tempDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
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

    func testLoadLibraryFromEmptyReturnsDemos() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()

        guard case .demos(let error, let organization, let manifestPresent) = result else {
            XCTFail("Expected .demos, got \(result)")
            return
        }
        XCTAssertNil(error)
        XCTAssertTrue(organization.isEmpty)
        XCTAssertFalse(manifestPresent)
    }

    func testFreshLoadsKeepUnknownWorkoutAndItsOrganizationUntilCompatibilityReturns() async throws {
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
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: compatible) as? [String: Any])
        json["source"] = "future-workout-source"
        let incompatible = try JSONSerialization.data(withJSONObject: json)
        try incompatible.write(to: url, options: .atomic)

        for _ in 0..<2 {
            let freshStore = FileWorkoutLibraryStore(rootURL: tempDir)
            let result = await WorkoutLibraryStoreActor(store: freshStore).loadLibrary()
            guard case .workouts(let loaded, _, let favorites, let organization, let warning) = result else {
                return XCTFail("A readable neighboring workout must remain available")
            }
            XCTAssertEqual(loaded.map(\.id), [neighbor.id])
            XCTAssertNotNil(warning)
            XCTAssertEqual(organization.unloadableWorkoutIDs, [linked.id])
            XCTAssertEqual(favorites, [linked.id])
            XCTAssertEqual(organization.tagAssignments, [tagAssignment])
            XCTAssertEqual(organization.routeGroupAssignments, [routeAssignment])
            XCTAssertEqual(try? Data(contentsOf: url), incompatible)
            let manifest = try freshStore.loadManifest()
            XCTAssertEqual(manifest.workoutIDs, [linked.id, neighbor.id])
            XCTAssertEqual(manifest.favoriteWorkoutIDs, [linked.id])
            XCTAssertEqual(manifest.tagAssignments, [tagAssignment])
            XCTAssertEqual(manifest.routeGroupAssignments, [routeAssignment])
            XCTAssertEqual(manifest.routeGroups.map(\.id), [group.id])
        }

        try compatible.write(to: url, options: .atomic)
        let recovered = await WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: tempDir)).loadLibrary()
        guard case .workouts(let loaded, _, let favorites, let organization, let warning) = recovered else {
            return XCTFail("The restored workout must load")
        }
        XCTAssertEqual(loaded.map(\.id), [linked.id, neighbor.id])
        XCTAssertEqual(favorites, [linked.id])
        XCTAssertEqual(organization.tagAssignments, [tagAssignment])
        XCTAssertEqual(organization.routeGroupAssignments, [routeAssignment])
        XCTAssertNil(warning)
    }

    func testSnapshotRewriteRefusesUnknownNestedFields() async throws {
        let workout = makeWorkout(name: "Forward-readable")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: [workout.id]))
        let url = tempDir.appendingPathComponent("workouts/\(workout.id.uuidString).json")
        let contents = try Data(contentsOf: url)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        var metadata = try XCTUnwrap(json["metadata"] as? [String: Any])
        metadata["futureData"] = ["note": "preserve", "unknownNull": NSNull()]
        json["metadata"] = metadata
        let original = try JSONSerialization.data(withJSONObject: json)
        try original.write(to: url, options: .atomic)

        let result = await WorkoutLibraryStoreActor(store: store).loadLibrary()
        guard case .workouts(let loaded, _, _, _, let warning) = result else {
            return XCTFail("The recognized fields remain readable")
        }
        XCTAssertEqual(loaded.map(\.id), [workout.id])
        XCTAssertNil(warning)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertThrowsError(try store.saveWorkout(workout))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testReadFailureKeepsReferenceAndOnlyStagedDebrisIsCleaned() async throws {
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
        XCTAssertThrowsError(try store.loadWorkout(id: workout.id)) { error in
            XCTAssertNil(error as? WorkoutLibraryError, "Read failures must not masquerade as corrupt data")
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            XCTAssertEqual((error as NSError).code, NSFileReadNoPermissionError)
        }

        for _ in 0..<2 {
            let freshStore = FileWorkoutLibraryStore(rootURL: tempDir)
            let result = await WorkoutLibraryStoreActor(store: freshStore).loadLibrary()
            guard case .demos(let warning, let organization, let manifestPresent) = result else {
                return XCTFail("No readable persisted workouts")
            }
            XCTAssertNotNil(warning)
            XCTAssertTrue(manifestPresent)
            XCTAssertEqual(organization.unloadableWorkoutIDs, [workout.id])
            XCTAssertEqual(try freshStore.loadManifest(), manifest)
            XCTAssertTrue(freshStore.workoutExists(id: orphan.id))
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: protected.path)
        XCTAssertEqual(try Data(contentsOf: protected), original)
    }





    func testCurrentSnapshotLoadsWithoutRewrite() async throws {
        let current = makeWorkout(name: "Already Current")
        let rewriteFailingStore = WriteFailingStore(workout: current)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: rewriteFailingStore)

        let result = await actor.loadLibrary()

        guard case .workouts(let loaded, let selectedID, _, _, let warning) = result else {
            XCTFail("Expected current workout, got \(result)")
            return
        }
        XCTAssertEqual(loaded, [WorkoutSummary(current)])
        XCTAssertEqual(selectedID, current.id)
        XCTAssertNil(warning)
        XCTAssertEqual(rewriteFailingStore.saveWorkoutCallCount, 0)
    }

    // MARK: - Concurrent Additions Preserve All IDs

    func testConcurrentAdditionsPreserveAllIDs() async throws {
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
            XCTFail("Expected .workouts")
            return
        }

        let loadedIDs = Set(loaded.map(\.id))
        let expectedIDs = Set(workouts.map(\.id))
        XCTAssertEqual(loadedIDs, expectedIDs, "All workout IDs should be preserved after concurrent adds")
    }

    // MARK: - Duplicate Add Is Idempotent

    func testDuplicateAddIsIdempotent() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workout = makeWorkout(name: "Duplicate")

        try await actor.addWorkout(workout, select: true)
        try await actor.addWorkout(workout, select: true) // second add

        let manifest = try store.loadManifest()
        let count = manifest.workoutIDs.filter { $0 == workout.id }.count
        XCTAssertEqual(count, 1, "Duplicate ID should appear exactly once")
    }

    func testCancellationBeforeAddWorkoutPersistsNothing() async throws {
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

        XCTAssertTrue(wasCancelled)
        XCTAssertFalse(store.workoutExists(id: workout.id))
        XCTAssertThrowsError(try store.loadManifest()) { error in
            guard case WorkoutLibraryError.manifestMissing = error else {
                XCTFail("Expected manifestMissing, got \(error)")
                return
            }
        }
    }

    // MARK: - Add Rollback On Manifest Failure

    func testAddRollbackOnManifestFailure() async throws {
        let failingStore = ManifestFailingStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: failingStore)
        let workout = makeWorkout(name: "Rollback")

        do {
            try await actor.addWorkout(workout, select: true)
            XCTFail("Expected error")
        } catch {
            // Expected: manifest write failed
        }

        // Verify the rollback path was triggered: saveManifest was called,
        // and deleteWorkout was called to clean up the saved workout file.
        XCTAssertTrue(failingStore.saveManifestCallCount > 0)
        XCTAssertEqual(failingStore.deletedWorkoutIDs, [workout.id])
    }

    // MARK: - Add Propagates Non-Manifest-Missing Errors

    func testAddPropagatesManifestCorruptedError() async throws {
        let corruptedStore = ManifestCorruptedStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: corruptedStore)
        let workout = makeWorkout(name: "Corrupted")

        do {
            try await actor.addWorkout(workout, select: true)
            XCTFail("Expected manifestCorrupted error")
        } catch let error as WorkoutLibraryError {
            if case .manifestCorrupted = error {
                // Expected
            } else {
                XCTFail("Expected manifestCorrupted, got \(error)")
            }
        }
    }

    // MARK: - Delete Transaction Success

    func testDeleteTransactionSuccess() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")

        try await actor.addWorkout(w1, select: true)
        try await actor.addWorkout(w2, select: false)

        let result = try await actor.deleteWorkout(id: w1.id, newSelectedID: w2.id)
        XCTAssertEqual(result, .deletedSelected)

        let manifest = try store.loadManifest()
        XCTAssertEqual(manifest.workoutIDs, [w2.id])
        XCTAssertEqual(manifest.selectedWorkoutID, w2.id)
        XCTAssertFalse(store.workoutExists(id: w1.id))
    }

    // MARK: - Delete Manifest Failure Leaves Workout Intact

    func testDeleteManifestFailureLeavesWorkoutIntact() async throws {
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
            XCTFail("Expected error")
        } catch {
            // Expected: manifest save failed
        }

        // Workout file should still exist (we used the real store for writes).
        XCTAssertTrue(store.workoutExists(id: workout.id))
    }

    // MARK: - Orphaned File Policy

    func testOrphanedFileThrowsError() async throws {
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
            XCTFail("Expected orphanedFile error")
        } catch let error as WorkoutLibraryStoreError {
            if case .orphanedFile = error {
                // Expected
            } else {
                XCTFail("Expected orphanedFile, got \(error)")
            }
        }
    }

    // MARK: - Rapid Selection Preserves Newest

    func testRapidSelectionPreservesNewest() async throws {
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
        XCTAssertEqual(manifest.selectedWorkoutID, newest)
    }

    // MARK: - Corrupt Manifest Not Overwritten

    func testCorruptManifestNotOverwritten() async throws {
        try store.ensureDirectoriesExist()
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try "{bad json".data(using: .utf8)!.write(to: manifestURL)

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary()

        guard case .demos(let error, _, _) = result else {
            XCTFail("Expected .demos for corrupt manifest")
            return
        }
        XCTAssertNotNil(error)
        XCTAssertTrue(error!.contains("Failed to load library"))

        // Verify the corrupt manifest was NOT overwritten.
        let rawData = try Data(contentsOf: manifestURL)
        let rawString = String(data: rawData, encoding: .utf8)!
        XCTAssertTrue(rawString.contains("bad json"), "Corrupt manifest should not be overwritten")
    }

    // MARK: - Store Operations Serialize

    func testStoreOperationsSerialize() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        let workouts = (0..<20).map { makeWorkout(name: "Serial \($0)") }

        // Interleave adds and deletes.
        for workout in workouts.prefix(10) {
            try await actor.addWorkout(workout, select: false)
        }
        // Nothing is selected, so each delete is of a non-selected workout.
        for workout in workouts.prefix(5) {
            let deleted = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
            XCTAssertEqual(deleted, .deletedNonSelected)
        }
        for workout in workouts.suffix(10) {
            try await actor.addWorkout(workout, select: false)
        }

        let result = await actor.loadLibrary()
        guard case .workouts(let loaded, _, _, _, _) = result else {
            XCTFail("Expected .workouts")
            return
        }

        // Should have workouts 5..19 (first 5 deleted, 5..9 kept, 10..19 added).
        XCTAssertEqual(loaded.count, 15)
    }

    // MARK: - Not-In-Manifest Delete Returns Correctly

    func testDeleteNonexistentWorkoutReturnsNotInManifest() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: []))

        let result = try await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        XCTAssertEqual(result, .notInManifest)
    }

    func testDeleteWithNoManifestReturnsNotInManifest() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        let result = try? await actor.deleteWorkout(id: UUID(), newSelectedID: nil)
        XCTAssertEqual(result, .notInManifest)
    }

    // MARK: - Favourites & Metadata

    func testSetFavoritePersistsAndIsIdempotent() async throws {
        let workout = makeWorkout(name: "Fav")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        try await actor.setFavorite(true, workoutID: workout.id)
        try await actor.setFavorite(true, workoutID: workout.id)

        let manifest = try store.loadManifest()
        XCTAssertEqual(manifest.favoriteWorkoutIDs, [workout.id])

        try await actor.setFavorite(false, workoutID: workout.id)
        let cleared = try store.loadManifest()
        XCTAssertTrue(cleared.favoriteWorkoutIDs.isEmpty)
    }

    func testSetFavoriteMissingIDThrows() async {
        let actor = WorkoutLibraryStoreActor(store: store)
        do {
            try await actor.setFavorite(true, workoutID: UUID())
            XCTFail("Expected error")
        } catch let error as WorkoutLibraryStoreError {
            guard case .workoutNotInLibrary = error else {
                XCTFail("Unexpected \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected \(error)")
        }
    }

    func testDeleteRemovesFavorite() async throws {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        try await actor.setFavorite(true, workoutID: workout.id)
        _ = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        let manifest = try store.loadManifest()
        XCTAssertTrue(manifest.favoriteWorkoutIDs.isEmpty)
        XCTAssertTrue(manifest.workoutIDs.isEmpty)
    }

    func testBatchImportPreservesFavorites() async throws {
        let existing = makeWorkout(name: "Existing")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(existing, select: true)
        try await actor.setFavorite(true, workoutID: existing.id)

        let staged = makeWorkout(name: "Staged")
        let token = try await actor.beginBatchImport()
        try await actor.stageWorkout(staged, in: token)
        _ = try await actor.commitBatchImport(token, selectedWorkoutID: staged.id)

        let manifest = try store.loadManifest()
        XCTAssertTrue(manifest.favoriteWorkoutIDs.contains(existing.id))
        XCTAssertFalse(manifest.favoriteWorkoutIDs.contains(staged.id))
        XCTAssertEqual(manifest.workoutIDs, [existing.id, staged.id])
    }

    func testUpdateMetadataNameAndNotes() async throws {
        let workout = makeWorkout(name: "Original")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)

        let updated = try await actor.updateWorkoutMetadata(
            workoutID: workout.id,
            name: "  Renamed  ",
            notes: "Personal note"
        )
        XCTAssertEqual(updated.metadata.name, "Renamed")
        XCTAssertEqual(updated.metadata.notes, "Personal note")
        XCTAssertEqual(updated.id, workout.id)
        XCTAssertEqual(updated.routePoints.count, workout.routePoints.count)

        let loaded = try store.loadWorkout(id: workout.id)
        XCTAssertEqual(loaded.metadata.name, "Renamed")
        XCTAssertEqual(loaded.metadata.notes, "Personal note")
    }

    func testUpdateMetadataClearNameRestoresNil() async throws {
        let workout = makeWorkout(name: "Named")
        let actor = WorkoutLibraryStoreActor(store: store)
        try await actor.addWorkout(workout, select: true)
        let updated = try await actor.updateWorkoutMetadata(
            workoutID: workout.id,
            name: "   ",
            notes: nil
        )
        XCTAssertNil(updated.metadata.name)
    }

    func testUpdateMetadataRejectsNUL() async {
        let workout = makeWorkout()
        let actor = WorkoutLibraryStoreActor(store: store)
        do {
            try await actor.addWorkout(workout, select: true)
            _ = try await actor.updateWorkoutMetadata(
                workoutID: workout.id,
                name: "bad\0name",
                notes: nil
            )
            XCTFail("Expected invalid metadata")
        } catch let error as WorkoutLibraryStoreError {
            guard case .invalidMetadata = error else {
                XCTFail("Unexpected \(error)")
                return
            }
        } catch {
            XCTFail("Unexpected \(error)")
        }
    }

    func testLoadLibraryRepairsAndPersistsMissingFavoriteIDs() async throws {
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
            XCTFail("Expected workouts")
            return
        }
        XCTAssertEqual(favorites, [workout.id])
        let persisted = try JSONDecoder().decode(
            WorkoutLibraryManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        XCTAssertEqual(persisted.favoriteWorkoutIDs, [workout.id])
    }

    func testLoadLibraryRepairsFavoritesInEmptyManifest() async throws {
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
            XCTFail("Expected demos")
            return
        }
        XCTAssertNil(warning)
        XCTAssertTrue(manifestPresent)
        XCTAssertTrue(organization.tagAssignments.isEmpty)

        let persisted = try JSONDecoder().decode(
            WorkoutLibraryManifest.self,
            from: Data(contentsOf: manifestURL)
        )
        XCTAssertTrue(persisted.favoriteWorkoutIDs.isEmpty)
    }

    func testEmptyLibraryPreservesTagsAndSmartCollections() async throws {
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
            XCTFail("Expected demos for empty library, got \(result)")
            return
        }
        XCTAssertNil(warning)
        XCTAssertTrue(manifestPresent)
        XCTAssertEqual(organization.tags.map(\.id), [tag.id])
        // Assignments for missing workouts are dropped; the tag definition remains.
        XCTAssertTrue(organization.tagAssignments.isEmpty)
        XCTAssertEqual(organization.smartCollections.map(\.id), [collection.id])
        // Collection still references an existing tag ID — keep the filter.
        if case .selected(let ids, .any) = organization.smartCollections[0].query.filter.tags {
            XCTAssertEqual(ids, [tag.id])
        } else {
            XCTFail("Expected preserved selected tag filter, got \(organization.smartCollections[0].query.filter.tags)")
        }

        let persisted = try store.loadManifest()
        XCTAssertEqual(persisted.tags.map(\.id), [tag.id])
        XCTAssertTrue(persisted.tagAssignments.isEmpty)
        XCTAssertEqual(persisted.smartCollections.count, 1)
    }

    // MARK: - Persistence-only store

    func testPersistenceOnlyStoreLoadsSavesAndDeletes() async throws {
        let persistenceOnly = PersistenceOnlyStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: persistenceOnly)
        let workout = makeWorkout(name: "Persistence only")

        try await actor.addWorkout(workout, select: true)
        XCTAssertTrue(persistenceOnly.workoutExists(id: workout.id))
        XCTAssertEqual(try persistenceOnly.loadManifest().workoutIDs, [workout.id])

        let result = await actor.loadLibrary()
        guard case .workouts(let loaded, let selectedID, _, _, _) = result else {
            XCTFail("Expected .workouts, got \(result)")
            return
        }
        XCTAssertEqual(loaded.map(\.id), [workout.id])
        XCTAssertEqual(selectedID, workout.id)

        let deleted = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)
        XCTAssertEqual(deleted, .deletedSelected)
        XCTAssertFalse(persistenceOnly.workoutExists(id: workout.id))
        XCTAssertEqual(try persistenceOnly.loadManifest().workoutIDs, [])
    }

    func testPersistenceOnlyStoreRefusesBatchStagingWithTheStoreError() async throws {
        let persistenceOnly = PersistenceOnlyStore()
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: persistenceOnly)
        let token = try await actor.beginBatchImport()

        do {
            try await actor.stageWorkout(makeWorkout(), in: token)
            XCTFail("Expected the staging refusal")
        } catch let error as WorkoutLibraryError {
            // The error that the unsplit protocol's default stageWorkout threw.
            XCTAssertEqual(error, .writeFailed(coreLocalized("Batch staging is not supported by this store")))
        }

        await actor.rollbackBatchImport(token)
        let active = await actor.hasActiveBatch
        XCTAssertFalse(active)
        XCTAssertThrowsError(try persistenceOnly.loadManifest()) { error in
            guard case WorkoutLibraryError.manifestMissing = error else {
                return XCTFail("Expected manifestMissing, got \(error)")
            }
        }
    }
}

// MARK: - Test Fakes

/// Store that fails on saveManifest to test rollback behavior.
private final class ManifestFailingStore: WorkoutLibraryStoring, @unchecked Sendable {
    private(set) var saveManifestCallCount = 0
    private(set) var deletedWorkoutIDs: [UUID] = []

    func loadManifest() throws -> WorkoutLibraryManifest {
        WorkoutLibraryManifest()
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        saveManifestCallCount += 1
        throw WorkoutLibraryError.writeFailed("simulated manifest failure")
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        throw WorkoutLibraryError.workoutFileMissing(id)
    }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {
        deletedWorkoutIDs.append(id)
    }

    func workoutExists(id: UUID) -> Bool { false }
}

/// Store that fails on saveManifest only during delete (for delete-failure tests).
private final class ManifestFailingOnDeleteStore: WorkoutLibraryStoring, @unchecked Sendable {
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
private final class FileDeleteFailingStore: WorkoutLibraryStoring, @unchecked Sendable {
    private var manifest: WorkoutLibraryManifest
    private let workout: RunWorkout

    init(workout: RunWorkout) {
        self.workout = workout
        self.manifest = WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        )
    }

    func loadManifest() throws -> WorkoutLibraryManifest { manifest }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        self.manifest = manifest
    }

    func loadWorkout(id: UUID) throws -> RunWorkout { workout }

    func saveWorkout(_ workout: RunWorkout) throws {}

    func deleteWorkout(id: UUID) throws {
        throw WorkoutLibraryError.writeFailed("simulated file deletion failure")
    }

    func workoutExists(id: UUID) -> Bool { id == workout.id }
}

/// Store that always returns manifestCorrupted from loadManifest.
private final class ManifestCorruptedStore: WorkoutLibraryStoring, @unchecked Sendable {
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

private final class WriteFailingStore: WorkoutLibraryStoring, @unchecked Sendable {
    let storedWorkout: RunWorkout
    private var manifest: WorkoutLibraryManifest
    private(set) var saveWorkoutCallCount = 0

    init(workout: RunWorkout) {
        storedWorkout = workout
        manifest = WorkoutLibraryManifest(
            workoutIDs: [workout.id],
            selectedWorkoutID: workout.id
        )
    }

    func loadManifest() throws -> WorkoutLibraryManifest { manifest }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        self.manifest = manifest
    }

    func loadWorkout(id: UUID) throws -> RunWorkout { storedWorkout }

    func saveWorkout(_ workout: RunWorkout) throws {
        saveWorkoutCallCount += 1
        throw WorkoutLibraryError.writeFailed("simulated write failure")
    }

    func deleteWorkout(id: UUID) throws {}

    func workoutExists(id: UUID) -> Bool { id == storedWorkout.id }
}

/// A store with the persistence role alone: a package consumer's store that
/// never adopted `WorkoutBatchStaging`.
private final class PersistenceOnlyStore: WorkoutLibraryPersisting, @unchecked Sendable {
    private var manifest: WorkoutLibraryManifest?
    private var workouts: [UUID: RunWorkout] = [:]

    func loadManifest() throws -> WorkoutLibraryManifest {
        guard let manifest else {
            throw WorkoutLibraryError.manifestMissing("no manifest")
        }
        return manifest
    }

    func saveManifest(_ manifest: WorkoutLibraryManifest) throws {
        self.manifest = manifest
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        guard let workout = workouts[id] else {
            throw WorkoutLibraryError.workoutFileMissing(id)
        }
        return workout
    }

    func saveWorkout(_ workout: RunWorkout) throws {
        workouts[workout.id] = workout
    }

    func deleteWorkout(id: UUID) throws {
        workouts[id] = nil
    }

    func workoutExists(id: UUID) -> Bool {
        workouts[id] != nil
    }
}
