import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// Store-actor route-group passes and manual mutations over a real
/// file-backed library in a temp directory.
@Suite final class RouteGroupingStoreActorTests {
    private let tempDirectory: URL
    private let store: FileWorkoutLibraryStore
    private let actor: WorkoutLibraryStoreActor

    init() {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("route-grouping-store-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        store = FileWorkoutLibraryStore(rootURL: tempDirectory)
        actor = WorkoutLibraryStoreActor(store: store)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    /// A loop with a distinct base latitude so route families do not overlap.
    private func loopRuns(
        sideMeters: Double,
        count: Int,
        latitude: Double,
        firstDayOffset: Int = 0,
        stepMeters: Double = 20
    ) -> [RunWorkout] {
        (0..<count).map { index in
            let date = RouteGroupingFixtures.epoch.addingTimeInterval(
                Double(index + firstDayOffset) * 86_400
            )
            let points = RouteGroupingFixtures.squareLoop(
                sideMeters: sideMeters,
                stepMeters: stepMeters,
                date: date
            )
                .map { point in
                    RoutePoint(
                        timestamp: point.timestamp,
                        latitude: point.latitude + (latitude - RouteGroupingFixtures.baseLatitude),
                        longitude: point.longitude,
                        distanceFromStartMeters: point.distanceFromStartMeters,
                        elapsedSeconds: point.elapsedSeconds,
                        paceSecondsPerKilometer: point.paceSecondsPerKilometer,
                        routeSegmentIndex: point.routeSegmentIndex
                    )
                }
            return RouteGroupingFixtures.workout(points: points, date: date)
        }
    }

    private func addAll(_ workouts: [RunWorkout]) async throws {
        for workout in workouts {
            try await actor.addWorkout(workout, select: false)
        }
    }

    // MARK: - Incremental assignment + backfill

    @Test func testAssignRouteGroupsPersistsMembershipAndIsIdempotent() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)

        let first = try await actor.assignRouteGroups(for: runs.map(\.id))
        #expect(first.joinedCount == 2)
        #expect(first.createdCount == 1)
        #expect(first.groups.count == 1)

        // Re-running the pass with current-version records is a no-op.
        let second = try await actor.assignRouteGroups(for: runs.map(\.id))
        #expect(second.joinedCount == 0)
        #expect(second.createdCount == 0)
        #expect(second.groups.count == 1)
        #expect(second.assignments.count == 3)

        // The manifest on disk carries the records (nil marker durability).
        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(manifest.routeGroupAssignments.count == 3)
    }

    @Test func testBackfillAssignsEverythingThenIdles() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)

        let backfill = try await actor.backfillRouteGroupAssignments()
        #expect(backfill.groups.count == 2)
        #expect(backfill.assignments.count == 4)

        let again = try await actor.backfillRouteGroupAssignments()
        #expect(again.groups.count == 2)
        #expect(again.joinedCount + again.createdCount == 0)
    }




    /// Facts cached by an older version must not reject a match: the
    /// backfill recomputes them first and keeps the pinned representative.
    @Test func testBackfillRefreshesStaleRepresentativeFactsAndKeepsThePin() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        var manifest = try store.loadManifest()
        let group = try #require(manifest.routeGroups.first)
        let representativeID = try #require(group.representativeSummary?.workoutID)
        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: representativeID)
        let pending = try #require(runs.first { $0.id != representativeID })

        // Stale cached facts fall below the minimum route distance.
        manifest = try store.loadManifest()
        manifest.routeGroups[0].representativeSummary?.facts.totalDistanceMeters = 400
        manifest.routeGroupAssignments.removeAll { $0.workoutID == pending.id }
        try store.saveManifest(manifest)

        let result = try await actor.backfillRouteGroupAssignments()
        #expect(result.groups.count == 1, "the run joins its route, not a new group")
        manifest = try store.loadManifest()
        #expect(manifest.routeGroupAssignment(forWorkoutID: pending.id)?.groupID == group.id)
        #expect(manifest.routeGroups[0].pinnedRepresentativeWorkoutID == representativeID)
        #expect(manifest.routeGroups[0].representativeSummary?.workoutID == representativeID)
        #expect((manifest.routeGroups[0].representativeSummary?.facts.totalDistanceMeters ?? 0) > 500)
    }

    // MARK: - Re-cluster

    @Test func testReclusterReplacesGroupsAtomicallyAndCarriesNames() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let oldGroup = try #require(try store.loadManifest().routeGroups.first)

        try await actor.renameRouteGroup(id: oldGroup.id, name: "Named Loop")
        let result = try await actor.reclusterRouteGroups()

        #expect(result.groups.count == 1)
        #expect(result.groups[0].name == "Named Loop", "user names survive re-cluster")
        #expect(result.workoutCount == 3)
    }

    /// A single unreadable workout aborts the full re-cluster before it
    /// replaces the manifest, so group names and pins remain intact.
    @Test func testReclusterFailsWithoutPersistingWhenAWorkoutCannotBeRead() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.loadManifest().routeGroups.first)
        try await actor.renameRouteGroup(id: group.id, name: "Morning Loop")
        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: runs[0].id)
        let before = try store.loadManifest()

        let unreadable = tempDirectory
            .appendingPathComponent("workouts")
            .appendingPathComponent("\(runs[0].id.uuidString).json")
        try Data("not a workout".utf8).write(to: unreadable, options: .atomic)

        do {
            _ = try await actor.reclusterRouteGroups()
            Issue.record("Expected re-cluster to throw for an unreadable workout")
        } catch let error as WorkoutLibraryStoreError {
            guard case .reclusterUnreadableWorkouts(let count) = error else {
                Issue.record("Expected reclusterUnreadableWorkouts, got \(error)"); return
            }
            #expect(count == 1)
            #expect(error.localizedDescription.contains("1"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let after = try store.loadManifest()
        #expect(after.routeGroups == before.routeGroups)
        #expect(after.routeGroupAssignments == before.routeGroupAssignments)
        #expect(after.routeGroups.first?.name == "Morning Loop")
        #expect(after.routeGroups.first?.pinnedRepresentativeWorkoutID == runs[0].id)
    }

    /// A manifest key whose file carries a different embedded ID is unloadable,
    /// so Re-cluster Routes must stop rather than feed both records to grouping.
    @Test func testReclusterTreatsAManifestKeyIdentityMismatchAsUnreadable() async throws {
        let valid = try #require(loopRuns(sideMeters: 1_250, count: 1, latitude: 37.0).first)
        try await addAll([valid])
        let stored = try #require(
            loopRuns(sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 1).first
        )
        try store.saveWorkout(stored)
        let misfiled = UUID()
        let workouts = tempDirectory.appendingPathComponent("workouts")
        try FileManager.default.moveItem(
            at: workouts.appendingPathComponent("\(stored.id.uuidString).json"),
            to: workouts.appendingPathComponent("\(misfiled.uuidString).json")
        )
        var manifest = try store.loadManifest()
        manifest.workoutIDs.append(misfiled)
        try store.saveManifest(manifest)

        do {
            _ = try await actor.reclusterRouteGroups()
            Issue.record("Expected re-cluster to refuse the manifest-key mismatch")
        } catch let error as WorkoutLibraryStoreError {
            guard case .reclusterUnreadableWorkouts(let count) = error else {
                Issue.record("Expected reclusterUnreadableWorkouts, got \(error)"); return
            }
            #expect(count == 1)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    // MARK: - Materialized derived names

    @Test func testDerivedNameIsPersistedAtCreationAndSurvivesReclusterAndRename() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let created = try #require(try store.loadManifest().routeGroups.first)
        let derived = try #require(created.derivedName, "a new group is named when first persisted")
        #expect(created.name == nil, "a derived name is never stored as a user name")

        let reclustered = try await actor.reclusterRouteGroups()
        #expect(reclustered.groups[0].id != created.id)
        #expect(reclustered.groups[0].derivedName == derived, "re-cluster carries the derived name")

        try await actor.renameRouteGroup(id: reclustered.groups[0].id, name: "Canal Loop")
        try await actor.renameRouteGroup(id: reclustered.groups[0].id, name: nil)
        let reset = try #require(try store.loadManifest().routeGroups.first)
        #expect(reset.name == nil)
        #expect(reset.derivedName == derived, "clearing a rename returns the stable original")
    }

    /// #165: a joiner that outranks the representative re-picks it, and
    /// the new representative's facts would derive a different name. The
    /// stored name must not move — only a rename changes what the user sees.
    @Test func testDerivedNameSurvivesRepresentativeRepickOnJoin() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let before = try #require(try store.loadManifest().routeGroups.first)
        let stored = try #require(before.derivedName)

        // Denser sampling outranks the current representative; the longer
        // side moves the rendered distance from 5.0 km to 5.1 km.
        let joiner = try #require(
            loopRuns(sideMeters: 1_275, count: 1, latitude: 37.0, firstDayOffset: 10, stepMeters: 10).first
        )
        try await addAll([joiner])
        let pass = try await actor.assignRouteGroups(for: [joiner.id])
        #expect(pass.joinedCount == 1, "the joiner must group with the loop")

        let after = try #require(try store.loadManifest().routeGroups.first { $0.id == before.id })
        #expect(after.representativeSummary?.workoutID == joiner.id, "the representative was re-picked")
        var unmaterialized = after
        unmaterialized.derivedName = nil
        let fresh = WorkoutRouteGroup.derivedDisplayNames(
            for: [unmaterialized],
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )[after.id]
        #expect(fresh != stored, "the new representative would derive a different name")
        #expect(after.derivedName == stored, "the stored name does not follow the re-pick")
    }

    @Test func testLoadLibraryMaterializesMissingDerivedNames() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)
        _ = try await actor.backfillRouteGroupAssignments()

        // Rewrite the manifest without the materialized name.
        var legacy = try store.loadManifest()
        let shown = WorkoutRouteGroup.derivedDisplayNames(
            for: legacy.routeGroups.map { group in
                var stripped = group
                stripped.derivedName = nil
                return stripped
            },
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
        for index in legacy.routeGroups.indices {
            legacy.routeGroups[index].derivedName = nil
        }
        try store.saveManifest(legacy)

        _ = await actor.loadLibrary()

        let migrated = try store.loadManifest()
        #expect(migrated.routeGroups.count == 2)
        for group in migrated.routeGroups {
            #expect(group.derivedName == shown[group.id], "migration keeps the name already shown")
        }
    }

    // MARK: - Manual mutations

    @Test func testRenameRouteGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.loadManifest().routeGroups.first)

        try await actor.renameRouteGroup(id: group.id, name: "  Morning Loop  ")
        var manifest = try store.loadManifest()
        #expect(manifest.routeGroups[0].name == "Morning Loop")

        try await actor.renameRouteGroup(id: group.id, name: "   ")
        manifest = try store.loadManifest()
        #expect(manifest.routeGroups[0].name == nil, "blank returns to the derived default")
    }

    @Test func testMergeRouteGroupsMovesMembers() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let manifestBefore = try store.loadManifest()
        #expect(manifestBefore.routeGroups.count == 2)
        let source = manifestBefore.routeGroups[0]
        let target = manifestBefore.routeGroups[1]

        try await actor.mergeRouteGroups(sourceID: source.id, into: target.id)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(manifest.routeGroups[0].id == target.id)
        #expect(manifest.routeGroupMemberIDs(groupID: target.id).count == 4)
        #expect(!(manifest.routeGroupAssignments.contains { $0.groupID == source.id }))
    }

    @Test func testRemoveWorkoutFromRouteGroupLeavesNilMarkerAndDropsEmptyGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let groupID = try #require(try store.loadManifest().routeGroups.first?.id)

        // Remove one member: the group survives with one member.
        try await actor.removeWorkoutFromRouteGroup(workoutID: runs[1].id)
        var manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(manifest.routeGroupID(forWorkoutID: runs[1].id) == nil)
        // The removal is an evaluated-nil record, not a pending absence:
        // the backfill (which only touches pending or stale records) must
        // not re-add the run. Its returned assignment list is the complete
        // manifest state, so assert the record itself stayed nil-grouped.
        let backfill = try await actor.backfillRouteGroupAssignments()
        #expect(backfill.joinedCount + backfill.createdCount == 0)
        #expect(backfill.assignments.first { $0.workoutID == runs[1].id }?.groupID == nil)

        // Remove the last member: the empty group disappears.
        try await actor.removeWorkoutFromRouteGroup(workoutID: runs[0].id)
        manifest = try store.loadManifest()
        #expect(manifest.routeGroups.isEmpty)
        #expect(manifest.routeGroupID(forWorkoutID: runs[0].id) == nil)
        _ = groupID
    }

    @Test func testPinRouteGroupRepresentative() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.loadManifest().routeGroups.first)

        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: runs[2].id)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups[0].pinnedRepresentativeWorkoutID == runs[2].id)
        #expect(manifest.routeGroups[0].representativeSummary?.workoutID == runs[2].id)

        // Pinning a non-member is rejected.
        do {
            try await actor.pinRouteGroupRepresentative(
                groupID: group.id,
                workoutID: UUID()
            )
            Issue.record("expected invalidRouteGroup")
        } catch WorkoutLibraryStoreError.invalidRouteGroup {
            // Expected.
        }
    }

    // MARK: - Deletion

    @Test func testDeleteWorkoutRepairsRouteGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))

        try await actor.deleteWorkout(id: runs[0].id, newSelectedID: nil)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(manifest.routeGroupMemberIDs(groupID: manifest.routeGroups[0].id).count == 2)
        #expect(manifest.routeGroupAssignment(forWorkoutID: runs[0].id) == nil)

        // Deleting every member removes the group.
        try await actor.deleteWorkout(id: runs[1].id, newSelectedID: nil)
        try await actor.deleteWorkout(id: runs[2].id, newSelectedID: nil)
        let emptied = try store.loadManifest()
        #expect(emptied.routeGroups.isEmpty)
    }

    // MARK: - Deletion interleaved with an assignment pass

    /// Deterministic handshake for the assignment-pass representative-loader
    /// suspension seam. The loader parks in `suspendLoader()`; the test
    /// awaits `waitForLoaderSuspension()` (cancellation-aware), interleaves
    /// other actor work while the pass is parked, then unparks with
    /// `release()`. Loader calls after the release — or while an earlier
    /// call is still parked — run straight through, so extra representative
    /// lookups cannot deadlock the pass.
    private final class LoaderSuspensionGate: Sendable {
        private struct State {
            var parkedLoader: CheckedContinuation<Void, Never>?
            var suspensionWaiter: CheckedContinuation<Bool, Never>?
            var released = false
            var parkedCount = 0
        }

        private let state = Mutex(State())

        /// Number of loader calls that actually parked (diagnostic).
        var parkCount: Int {
            state.withLock { $0.parkedCount }
        }

        func suspendLoader() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let outcome = state.withLock { state -> (resumeNow: Bool, waiter: CheckedContinuation<Bool, Never>?) in
                    if state.released || state.parkedLoader != nil {
                        return (true, nil)
                    }
                    state.parkedCount += 1
                    state.parkedLoader = continuation
                    let waiter = state.suspensionWaiter
                    state.suspensionWaiter = nil
                    return (false, waiter)
                }
                if outcome.resumeNow {
                    continuation.resume()
                }
                outcome.waiter?.resume(returning: true)
            }
        }

        @discardableResult
        func waitForLoaderSuspension() async -> Bool {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    let resumeNow = state.withLock { state -> Bool in
                        if state.parkedLoader != nil { return true }
                        state.suspensionWaiter = continuation
                        return false
                    }
                    if resumeNow {
                        continuation.resume(returning: true)
                    }
                }
            } onCancel: {
                let waiter = state.withLock { state -> CheckedContinuation<Bool, Never>? in
                    let waiter = state.suspensionWaiter
                    state.suspensionWaiter = nil
                    return waiter
                }
                waiter?.resume(returning: false)
            }
        }

        func release() {
            let loader = state.withLock { state -> CheckedContinuation<Void, Never>? in
                state.released = true
                let loader = state.parkedLoader
                state.parkedLoader = nil
                return loader
            }
            loader?.resume()
        }
    }

    /// Races `body` against a deadline and cancels the loser, so a broken
    /// handshake fails the test instead of hanging the suite. Returns `nil`
    /// only on timeout.
    private func withTestTimeout<T: Sendable>(
        seconds: TimeInterval = 10,
        _ body: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await body() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Reproduces issue #131: `deleteWorkout` completing inside the
    /// assignment pass's suspension window must survive the pass's final
    /// manifest write. The pass suspends deterministically through the
    /// loader seam (no sleep race): the representative loader parks after
    /// loading the snapshot, the delete commits while it is parked, and
    /// only then is the loader released.
    @Test func testDeleteWorkoutInsideAssignmentWindowSurvivesFinalWrite() async throws {
        // Two existing runs form one group; a pinned representative gives
        // the pass's pre-await state a pin and cached summary to resurrect.
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.loadManifest().routeGroups.first?.id)
        let representativeID = try #require(
            try store.loadManifest().routeGroups.first?.representativeSummary?.workoutID
        )
        try await actor.pinRouteGroupRepresentative(groupID: groupID, workoutID: representativeID)

        // A later run of the same route: the pass loads the group's
        // representative through the seam and joins the group.
        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, gate) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.deleteWorkout(id: representativeID, newSelectedID: nil)
        }
        #expect(gate.parkCount == 1)
        #expect(result.joinedCount == 1)

        // Assertions against the manifest reloaded from disk.
        let manifest = try store.loadManifest()
        #expect(
            !manifest.workoutIDs.contains(representativeID),
            "deleted workout resurrected in workoutIDs"
        )
        #expect(
            manifest.routeGroupAssignment(forWorkoutID: representativeID) == nil,
            "deleted workout resurrected in routeGroupAssignments"
        )
        for group in manifest.routeGroups {
            #expect(
                group.pinnedRepresentativeWorkoutID != (representativeID as UUID?),
                "deleted workout resurrected as a pinned representative"
            )
            #expect(
                group.representativeSummary?.workoutID != (representativeID as UUID?),
                "deleted workout resurrected as a representative summary"
            )
        }
        let presentIDs = Set(manifest.workoutIDs)
        for assignment in manifest.routeGroupAssignments {
            #expect(
                presentIDs.contains(assignment.workoutID),
                "assignment references a deleted workout: \(assignment.workoutID)"
            )
        }

        // The pass result reports the persisted state, not a pre-filter one.
        #expect(result.groups == manifest.routeGroups)
        #expect(result.assignments == manifest.routeGroupAssignments)
    }

    /// A rename committed inside the assignment window survives the pass's
    /// final write: group names are user intent the pass never computes.
    @Test func testRenameRouteGroupInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.loadManifest().routeGroups.first?.id)

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.renameRouteGroup(id: groupID, name: "Morning Loop")
        }

        #expect(result.joinedCount == 1)
        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(
            manifest.routeGroups[0].name == "Morning Loop",
            "rename committed inside the window is clobbered"
        )
        #expect(
            result.groups.first?.name == "Morning Loop",
            "the pass result reports the persisted name"
        )
    }

    /// A re-pin committed inside the assignment window survives the pass's
    /// final write, pin and cached summary together.
    @Test func testPinRouteGroupRepresentativeInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let family = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.loadManifest().routeGroups.first?.id)
        // family[0] is the derived representative; the in-window pin
        // targets a different member.

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.pinRouteGroupRepresentative(groupID: groupID, workoutID: family[1].id)
        }

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(
            manifest.routeGroups[0].pinnedRepresentativeWorkoutID == family[1].id,
            "pin committed inside the window is clobbered"
        )
        #expect(manifest.routeGroups[0].representativeSummary?.workoutID == family[1].id)
        #expect(result.groups.first?.pinnedRepresentativeWorkoutID == family[1].id)
    }

    /// A merge committed inside the assignment window survives the pass's
    /// final write: the merged-away source group is not resurrected by the
    /// pass's pre-await group list. The pass-matched group is the merge
    /// target here; the source is the other family's group.
    @Test func testMergeRouteGroupsInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let manifestBefore = try store.loadManifest()
        #expect(manifestBefore.routeGroups.count == 2)
        let targetID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyA[0].id))
        let sourceID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyB[0].id))

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }

        #expect(result.joinedCount == 1)
        let manifest = try store.loadManifest()
        #expect(
            manifest.routeGroups.count == 1,
            "merged-away source group resurrected by the pass's pre-await list"
        )
        #expect(manifest.routeGroups[0].id == targetID)
        #expect(manifest.routeGroupMemberIDs(groupID: targetID).count == 5)
        #expect(!(manifest.routeGroupAssignments.contains { $0.groupID == sourceID }))
    }

    /// #200: a merge committed inside the assignment window re-ranks the
    /// merge target's representative against the source's. The pass's
    /// pre-merge summary must not overwrite a merged-in representative that
    /// ranks higher.
    @Test func testMergedInRepresentativeInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        // A finer step gives more route points, so this family's representative ranks above A's.
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5, stepMeters: 10)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let before = try store.loadManifest()
        let targetID = try #require(before.routeGroupID(forWorkoutID: familyA[0].id))
        let sourceID = try #require(before.routeGroupID(forWorkoutID: familyB[0].id))
        let sourceSummary = try #require(before.routeGroups.first { $0.id == sourceID }?.representativeSummary)
        let targetSummary = try #require(before.routeGroups.first { $0.id == targetID }?.representativeSummary)
        #expect(sourceSummary.ranksAbove(targetSummary), "fixture: the merged-in representative must rank higher")

        let newcomer = loopRuns(sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5)[0]
        try await actor.addWorkout(newcomer, select: false)
        _ = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(
            manifest.routeGroups[0].representativeSummary?.workoutID == sourceSummary.workoutID,
            "the pass overwrote the merged-in, higher-ranked representative with its pre-merge summary"
        )
    }

    /// A pin on the merge target outranks any summary: the pin and its
    /// summary survive both the merge and the pass's final write.
    @Test func testPinnedRepresentativeWinsOverMergedInRepresentativeInsideAssignmentWindow() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5, stepMeters: 10)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let before = try store.loadManifest()
        let targetID = try #require(before.routeGroupID(forWorkoutID: familyA[0].id))
        let sourceID = try #require(before.routeGroupID(forWorkoutID: familyB[0].id))
        try await actor.pinRouteGroupRepresentative(groupID: targetID, workoutID: familyA[1].id)

        let newcomer = loopRuns(sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5)[0]
        try await actor.addWorkout(newcomer, select: false)
        _ = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 1)
        #expect(manifest.routeGroups[0].pinnedRepresentativeWorkoutID == familyA[1].id)
        #expect(manifest.routeGroups[0].representativeSummary?.workoutID == familyA[1].id)
    }


    /// Two assignment passes can overlap: one fires un-awaited after every
    /// import commit, and both hop off the actor at the matching pass.
    /// Whichever resumes last must not replace the group list with its own
    /// pre-await output — groups the other pass created survive, and their
    /// member records (already current-version) are not re-decided.
    @Test func testOverlappingAssignmentPassesKeepEachOthersGroups() async throws {
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let familyGroupID = try #require(try store.loadManifest().routeGroups.first?.id)

        // newcomer1 joins the family route (its pass parks on the
        // representative load); newcomer2 is a distinct route family whose
        // own pass creates a new group and completes while pass 1 parks.
        let newcomer1 = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        let newcomer2 = loopRuns(
            sideMeters: 900, count: 1, latitude: 40.5, firstDayOffset: 6
        )[0]
        try await actor.addWorkout(newcomer1, select: false)
        try await actor.addWorkout(newcomer2, select: false)

        let (result1, _) = try await runAssignmentPass(for: newcomer1.id) {
            _ = try await actor.assignRouteGroups(for: [newcomer2.id])
        }

        #expect(result1.joinedCount == 1)
        let manifest = try store.loadManifest()
        #expect(
            manifest.routeGroups.count == 2,
            "group created by the overlapping pass is discarded by the last write"
        )
        #expect(
            manifest.routeGroupID(forWorkoutID: newcomer2.id) != nil,
            "overlapping pass's assignment discarded"
        )
        #expect(manifest.routeGroupMemberIDs(groupID: familyGroupID).count == 3)
        #expect(result1.groups == manifest.routeGroups)
    }

    /// A merge committed inside the window whose **source** is the group the
    /// pass is matching into must not be undone, and the workout the pass
    /// matched into the source lands in the merge target on the pass's own
    /// write — where the user put its siblings — instead of waiting a pass
    /// in the backlog (#164). The merged-away source is not resurrected by
    /// the pass's pre-await group list, and the target keeps its name and
    /// pin.
    @Test func testNewcomerMatchedIntoGroupMergedAwayInsideAssignmentWindowLandsInMergeTarget() async throws {
        let familyS = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyT = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        try await addAll(familyS + familyT)
        _ = try await actor.assignRouteGroups(for: (familyS + familyT).map(\.id))

        let manifestBefore = try store.loadManifest()
        let sourceID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyS[0].id))
        let targetID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyT[0].id))
        // The target's user intent must ride out both the merge and the pass.
        try await actor.renameRouteGroup(id: targetID, name: "Target Route")
        try await actor.pinRouteGroupRepresentative(groupID: targetID, workoutID: familyT[1].id)

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }
        #expect(result.joinedCount == 1)

        let manifest = try store.loadManifest()
        #expect(
            manifest.routeGroup(id: sourceID) == nil,
            "merged-away source group resurrected by the pass's pre-await list"
        )
        let record = try #require(
            manifest.routeGroupAssignment(forWorkoutID: newcomer.id),
            "newcomer matched into the merged-away source was left in the backlog"
        )
        #expect(record.groupID == targetID, "newcomer did not follow the merge")
        let target = try #require(manifest.routeGroup(id: targetID))
        #expect(target.name == "Target Route")
        #expect(target.pinnedRepresentativeWorkoutID == familyT[1].id)
        #expect(target.representativeSummary?.workoutID == familyT[1].id)
        #expect(manifest.routeGroupMemberIDs(groupID: targetID).count == 5)
        assertEveryAssignmentReferencesAGroup(manifest)
        #expect(result.groups == manifest.routeGroups)
    }

    /// Chained merges inside one window — the matched group into B, then B
    /// into C — resolve through the journal to the surviving end of the
    /// chain. An unpinned target adopts the pass's source summary when the
    /// newcomer outranks the target's representative, the same rule
    /// `mergeRouteGroups` applies, so the representative is right on the
    /// first write too.
    @Test func testNewcomerFollowsChainedMergesInsideAssignmentWindow() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        let familyC = loopRuns(sideMeters: 1_100, count: 2, latitude: 40.0)
        try await addAll(familyA + familyB + familyC)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB + familyC).map(\.id))

        let manifestBefore = try store.loadManifest()
        let groupA = try #require(manifestBefore.routeGroupID(forWorkoutID: familyA[0].id))
        let groupB = try #require(manifestBefore.routeGroupID(forWorkoutID: familyB[0].id))
        let groupC = try #require(manifestBefore.routeGroupID(forWorkoutID: familyC[0].id))

        // A denser recording of family A's loop: more route points, so it
        // outranks every existing representative.
        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5, stepMeters: 10
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: groupA, into: groupB)
            try await actor.mergeRouteGroups(sourceID: groupB, into: groupC)
        }
        #expect(result.joinedCount == 1)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.map(\.id) == [groupC])
        #expect(manifest.routeGroupID(forWorkoutID: newcomer.id) == groupC)
        #expect(manifest.routeGroupMemberIDs(groupID: groupC).count == 7)
        #expect(
            manifest.routeGroup(id: groupC)?.representativeSummary?.workoutID == newcomer.id,
            "unpinned merge target was not re-ranked against the redirected newcomer"
        )
        assertEveryAssignmentReferencesAGroup(manifest)
        #expect(result.groups == manifest.routeGroups)
    }

    /// When the merge target is itself gone by the final write — here
    /// emptied by deliberate removals inside the same window — there is no
    /// surviving group to follow the merge into, so the newcomer falls back
    /// to record *absence*: the backlog marker, not an evaluated-nil
    /// "deliberately ungrouped" record, and the next pass re-matches it.
    @Test func testNewcomerFallsBackToBacklogWhenMergeTargetIsGoneByFinalWrite() async throws {
        let familyS = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyT = loopRuns(sideMeters: 900, count: 1, latitude: 38.5)
        try await addAll(familyS + familyT)
        _ = try await actor.assignRouteGroups(for: (familyS + familyT).map(\.id))

        let manifestBefore = try store.loadManifest()
        let sourceID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyS[0].id))
        let targetID = try #require(manifestBefore.routeGroupID(forWorkoutID: familyT[0].id))

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
            for member in familyS + familyT {
                try await actor.removeWorkoutFromRouteGroup(workoutID: member.id)
            }
        }
        #expect(result.joinedCount == 1)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroup(id: sourceID) == nil)
        #expect(manifest.routeGroup(id: targetID) == nil)
        #expect(
            manifest.routeGroupAssignment(forWorkoutID: newcomer.id) == nil,
            Comment(
                rawValue: "newcomer with no surviving merge target must fall back to record "
                    + "absence (the backlog marker), not keep any record"
            )
        )
        assertEveryAssignmentReferencesAGroup(manifest)
        #expect(result.groups == manifest.routeGroups)

        // Self-healing: with no interference, the next pass picks the
        // newcomer out of the backlog and gives it a record.
        _ = try await actor.assignRouteGroups(for: [newcomer.id])
        #expect(
            try store.loadManifest().routeGroupAssignment(forWorkoutID: newcomer.id) != nil,
            "backlogged newcomer is not re-assigned by the next pass"
        )
    }

    private func assertEveryAssignmentReferencesAGroup(
        _ manifest: WorkoutLibraryManifest,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let groupIDs = Set(manifest.routeGroups.map(\.id))
        for assignment in manifest.routeGroupAssignments {
            if let groupID = assignment.groupID {
                #expect(
                    groupIDs.contains(groupID),
                    "assignment references a missing group",
                    sourceLocation: sourceLocation
                )
            }
        }
    }

    /// The plain case the resurrect guard must not swallow: a pass whose
    /// newcomer founds a genuinely new group — an id in neither snapshot —
    /// still writes that group alongside the existing ones.
    @Test func testPassCreatedGroupStillLandsAlongsideExistingGroups() async throws {
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let existingGroupID = try #require(try store.loadManifest().routeGroups.first?.id)

        let newcomer = loopRuns(
            sideMeters: 900, count: 1, latitude: 40.5, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let result = try await actor.assignRouteGroups(for: [newcomer.id])
        #expect(result.createdCount == 1)

        let manifest = try store.loadManifest()
        #expect(manifest.routeGroups.count == 2)
        let createdGroup = try #require(manifest.routeGroups.first { $0.id != existingGroupID })
        #expect(manifest.routeGroupMemberIDs(groupID: createdGroup.id) == [newcomer.id])
        // The result reports the persisted groups; the encoder stores them
        // UUID-sorted while the in-memory list appends the created group,
        // so compare order-insensitively.
        #expect(
            result.groups.sorted { $0.id.uuidString < $1.id.uuidString } == manifest.routeGroups.sorted { $0.id.uuidString < $1.id.uuidString },
            "the pass result reports the persisted groups"
        )
    }

    /// Runs one assignment pass whose representative loader is parked on a
    /// suspension gate, executes `interleave` while the pass is suspended
    /// and the actor is free, then releases the loader and awaits the pass
    /// result. Fails the test (rather than hanging) if the pass never
    /// reaches the seam.
    @discardableResult
    private func runAssignmentPass(
        for workoutID: UUID,
        interleaving interleave: () async throws -> Void
    ) async throws -> (
        result: WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult,
        gate: LoaderSuspensionGate
    ) {
        let gate = LoaderSuspensionGate()
        await actor.setRouteGroupRepresentativeLoaderSuspension { await gate.suspendLoader() }

        let library: WorkoutLibraryStoreActor = actor
        let passTask = Task {
            try await library.assignRouteGroups(for: [workoutID])
        }
        defer { gate.release() }

        let suspended = await withTestTimeout { await gate.waitForLoaderSuspension() } ?? false
        #expect(suspended, "assignment pass never reached the representative-loader seam")
        try await interleave()
        gate.release()
        let result = try await passTask.value
        return (result, gate)
    }
}
