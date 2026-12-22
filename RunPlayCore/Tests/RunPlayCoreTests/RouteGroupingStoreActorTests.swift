import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// Store-actor route-group passes and manual mutations over a real
/// file-backed library in a temp directory.
@Suite(.timeLimit(.minutes(1))) final class RouteGroupingStoreActorTests {
    private let tempDirectory: URL
    private let store: SwiftDataWorkoutLibraryStore
    private let actor: WorkoutLibraryStoreActor

    init() {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("route-grouping-store-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDirectory)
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

        // The library on disk carries the records (nil marker durability).
        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(state.routeGroupAssignments.count == 3)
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
        var state = try store.savedState()
        let group = try #require(state.routeGroups.first)
        let representativeID = try #require(group.representativeSummary?.workoutID)
        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: representativeID)
        let pending = try #require(runs.first { $0.id != representativeID })

        // Stale cached facts fall below the minimum route distance.
        state = try store.savedState()
        state.routeGroups[0].representativeSummary?.facts.totalDistanceMeters = 400
        state.routeGroupAssignments.removeAll { $0.workoutID == pending.id }
        try store.save(state)

        let result = try await actor.backfillRouteGroupAssignments()
        #expect(result.groups.count == 1, "the run joins its route, not a new group")
        state = try store.savedState()
        #expect(state.routeGroupAssignment(forWorkoutID: pending.id)?.groupID == group.id)
        #expect(state.routeGroups[0].pinnedRepresentativeWorkoutID == representativeID)
        #expect(state.routeGroups[0].representativeSummary?.workoutID == representativeID)
        #expect((state.routeGroups[0].representativeSummary?.facts.totalDistanceMeters ?? 0) > 500)
    }

    // MARK: - Re-cluster

    @Test func testReclusterReplacesGroupsAtomicallyAndCarriesNames() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let oldGroup = try #require(try store.savedState().routeGroups.first)

        try await actor.renameRouteGroup(id: oldGroup.id, name: "Named Loop")
        let result = try await actor.reclusterRouteGroups()

        #expect(result.groups.count == 1)
        #expect(result.groups[0].name == "Named Loop", "user names survive re-cluster")
        #expect(result.workoutCount == 3)
    }

    /// A single unreadable workout aborts the full re-cluster before it
    /// replaces the library state, so group names and pins remain intact.
    @Test func testReclusterFailsWithoutPersistingWhenAWorkoutCannotBeRead() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.savedState().routeGroups.first)
        try await actor.renameRouteGroup(id: group.id, name: "Morning Loop")
        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: runs[0].id)
        let before = try store.savedState()

        try store.damageData(of: runs[0].id)

        let error = await #expect(throws: WorkoutLibraryStoreError.self) {
            _ = try await actor.reclusterRouteGroups()
        }
        guard let error, case .reclusterUnreadableWorkouts(let count) = error else {
            Issue.record("Expected reclusterUnreadableWorkouts, got \(String(describing: error))")
            return
        }
        #expect(count == 1)
        #expect(error.localizedDescription.contains("1"))

        let after = try store.savedState()
        #expect(after.routeGroups == before.routeGroups)
        #expect(after.routeGroupAssignments == before.routeGroupAssignments)
        #expect(after.routeGroups.first?.name == "Morning Loop")
        #expect(after.routeGroups.first?.pinnedRepresentativeWorkoutID == runs[0].id)
    }

    // MARK: - Materialized derived names

    @Test func testDerivedNameIsPersistedAtCreationAndSurvivesReclusterAndRename() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let created = try #require(try store.savedState().routeGroups.first)
        let derived = try #require(created.derivedName, "a new group is named when first persisted")
        #expect(created.name == nil, "a derived name is never stored as a user name")

        let reclustered = try await actor.reclusterRouteGroups()
        #expect(reclustered.groups[0].id != created.id)
        #expect(reclustered.groups[0].derivedName == derived, "re-cluster carries the derived name")

        try await actor.renameRouteGroup(id: reclustered.groups[0].id, name: "Canal Loop")
        try await actor.renameRouteGroup(id: reclustered.groups[0].id, name: nil)
        let reset = try #require(try store.savedState().routeGroups.first)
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
        let before = try #require(try store.savedState().routeGroups.first)
        let stored = try #require(before.derivedName)

        // Denser sampling outranks the current representative; the longer
        // side moves the rendered distance from 5.0 km to 5.1 km.
        let joiner = try #require(
            loopRuns(sideMeters: 1_275, count: 1, latitude: 37.0, firstDayOffset: 10, stepMeters: 10).first
        )
        try await addAll([joiner])
        let pass = try await actor.assignRouteGroups(for: [joiner.id])
        #expect(pass.joinedCount == 1, "the joiner must group with the loop")

        let after = try #require(try store.savedState().routeGroups.first { $0.id == before.id })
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

    // MARK: - Manual mutations

    @Test func testRenameRouteGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.savedState().routeGroups.first)

        try await actor.renameRouteGroup(id: group.id, name: "  Morning Loop  ")
        var state = try store.savedState()
        #expect(state.routeGroups[0].name == "Morning Loop")

        try await actor.renameRouteGroup(id: group.id, name: "   ")
        state = try store.savedState()
        #expect(state.routeGroups[0].name == nil, "blank returns to the derived default")
    }

    @Test func testMergeRouteGroupsMovesMembers() async throws {
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let stateBefore = try store.savedState()
        #expect(stateBefore.routeGroups.count == 2)
        let source = stateBefore.routeGroups[0]
        let target = stateBefore.routeGroups[1]

        try await actor.mergeRouteGroups(sourceID: source.id, into: target.id)

        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(state.routeGroups[0].id == target.id)
        #expect(state.routeGroupMemberIDs(groupID: target.id).count == 4)
        #expect(!(state.routeGroupAssignments.contains { $0.groupID == source.id }))
    }

    @Test func testRemoveWorkoutFromRouteGroupLeavesNilMarkerAndDropsEmptyGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let groupID = try #require(try store.savedState().routeGroups.first?.id)

        // Remove one member: the group survives with one member.
        try await actor.removeWorkoutFromRouteGroup(workoutID: runs[1].id)
        var state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(state.routeGroupID(forWorkoutID: runs[1].id) == nil)
        // The removal is an evaluated-nil record, not a pending absence:
        // the backfill (which only touches pending or stale records) must
        // not re-add the run. Its returned assignment list is the complete
        // library state state, so assert the record itself stayed nil-grouped.
        let backfill = try await actor.backfillRouteGroupAssignments()
        #expect(backfill.joinedCount + backfill.createdCount == 0)
        #expect(backfill.assignments.first { $0.workoutID == runs[1].id }?.groupID == nil)

        // Remove the last member: the empty group disappears.
        try await actor.removeWorkoutFromRouteGroup(workoutID: runs[0].id)
        state = try store.savedState()
        #expect(state.routeGroups.isEmpty)
        #expect(state.routeGroupID(forWorkoutID: runs[0].id) == nil)
        _ = groupID
    }

    /// The remaining member cannot be read, so the group has no
    /// representative. It must not keep the run that left it.
    @Test func testRemovedRepresentativeIsNotKeptWhenNoMemberCanBeRead() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let representative = try #require(try store.savedState().routeGroups.first?.representativeSummary?.workoutID)
        let other = try #require(runs.map(\.id).first { $0 != representative })
        try store.damageData(of: other)

        try await actor.removeWorkoutFromRouteGroup(workoutID: representative)

        let group = try #require(try store.savedState().routeGroups.first)
        #expect(group.representativeSummary == nil)
    }

    @Test func testPinRouteGroupRepresentative() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        let group = try #require(try store.savedState().routeGroups.first)

        try await actor.pinRouteGroupRepresentative(groupID: group.id, workoutID: runs[2].id)

        let state = try store.savedState()
        #expect(state.routeGroups[0].pinnedRepresentativeWorkoutID == runs[2].id)
        #expect(state.routeGroups[0].representativeSummary?.workoutID == runs[2].id)

        // Pinning a non-member is rejected.
        let error = await #expect(throws: WorkoutLibraryStoreError.self) {
            try await actor.pinRouteGroupRepresentative(
                groupID: group.id,
                workoutID: UUID()
            )
        }
        guard let error, case .invalidRouteGroup = error else {
            Issue.record("Expected invalidRouteGroup, got \(String(describing: error))")
            return
        }
    }

    // MARK: - Deletion

    @Test func testDeleteWorkoutRepairsRouteGroup() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))

        try await actor.deleteWorkout(id: runs[0].id, newSelectedID: nil)

        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(state.routeGroupMemberIDs(groupID: state.routeGroups[0].id).count == 2)
        #expect(state.routeGroupAssignment(forWorkoutID: runs[0].id) == nil)

        // Deleting every member removes the group.
        try await actor.deleteWorkout(id: runs[1].id, newSelectedID: nil)
        try await actor.deleteWorkout(id: runs[2].id, newSelectedID: nil)
        let emptied = try store.savedState()
        #expect(emptied.routeGroups.isEmpty)
    }

    /// A run that the user removed from its group keeps a record without a
    /// group. Deleting the run deletes that record too.
    @Test func testDeletingAnUngroupedRunDropsItsRecord() async throws {
        let runs = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(runs)
        _ = try await actor.assignRouteGroups(for: runs.map(\.id))
        try await actor.removeWorkoutFromRouteGroup(workoutID: runs[1].id)
        #expect(try store.savedState().routeGroupAssignment(forWorkoutID: runs[1].id) != nil)

        try await actor.deleteWorkout(id: runs[1].id, newSelectedID: nil)

        #expect(try store.savedState().routeGroupAssignments.map(\.workoutID) == [runs[0].id])
    }

    // MARK: - Deletion interleaved with an assignment pass

    /// Reproduces issue #131: `deleteWorkout` completing inside the
    /// assignment pass's suspension window must survive the pass's final
    /// write. The pass suspends deterministically through the
    /// loader seam (no sleep race): the representative loader parks after
    /// loading the snapshot, the delete commits while it is parked, and
    /// only then is the loader released.
    @Test func testDeleteWorkoutInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let actor = self.actor
        // Two existing runs form one group; a pinned representative gives
        // the pass's pre-await state a pin and cached summary to resurrect.
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.savedState().routeGroups.first?.id)
        let representativeID = try #require(
            try store.savedState().routeGroups.first?.representativeSummary?.workoutID
        )
        try await actor.pinRouteGroupRepresentative(groupID: groupID, workoutID: representativeID)

        // A later run of the same route: the pass loads the group's
        // representative through the seam and joins the group.
        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, loaderCallCount) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.deleteWorkout(id: representativeID, newSelectedID: nil)
        }
        #expect(loaderCallCount == 1)
        #expect(result.joinedCount == 1)

        // Assertions against the library state reloaded from disk.
        let state = try store.savedState()
        #expect(
            !state.workoutIDs.contains(representativeID),
            "deleted workout resurrected in workoutIDs"
        )
        #expect(
            state.routeGroupAssignment(forWorkoutID: representativeID) == nil,
            "deleted workout resurrected in routeGroupAssignments"
        )
        for group in state.routeGroups {
            #expect(
                group.pinnedRepresentativeWorkoutID != (representativeID as UUID?),
                "deleted workout resurrected as a pinned representative"
            )
            #expect(
                group.representativeSummary?.workoutID != (representativeID as UUID?),
                "deleted workout resurrected as a representative summary"
            )
        }
        let presentIDs = Set(state.workoutIDs)
        for assignment in state.routeGroupAssignments {
            #expect(
                presentIDs.contains(assignment.workoutID),
                "assignment references a deleted workout: \(assignment.workoutID)"
            )
        }

        // The pass result reports the persisted state, not a pre-filter one.
        #expect(result.groups == state.routeGroups)
        #expect(result.assignments == state.routeGroupAssignments)
    }

    /// A rename committed inside the assignment window survives the pass's
    /// final write: group names are user intent the pass never computes.
    @Test func testRenameRouteGroupInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let actor = self.actor
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.savedState().routeGroups.first?.id)

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.renameRouteGroup(id: groupID, name: "Morning Loop")
        }

        #expect(result.joinedCount == 1)
        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(
            state.routeGroups[0].name == "Morning Loop",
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
        let actor = self.actor
        let family = loopRuns(sideMeters: 1_250, count: 3, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let groupID = try #require(try store.savedState().routeGroups.first?.id)
        // family[0] is the derived representative; the in-window pin
        // targets a different member.

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.pinRouteGroupRepresentative(groupID: groupID, workoutID: family[1].id)
        }

        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(
            state.routeGroups[0].pinnedRepresentativeWorkoutID == family[1].id,
            "pin committed inside the window is clobbered"
        )
        #expect(state.routeGroups[0].representativeSummary?.workoutID == family[1].id)
        #expect(result.groups.first?.pinnedRepresentativeWorkoutID == family[1].id)
    }

    /// A merge committed inside the assignment window survives the pass's
    /// final write: the merged-away source group is not resurrected by the
    /// pass's pre-await group list. The pass-matched group is the merge
    /// target here; the source is the other family's group.
    @Test func testMergeRouteGroupsInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let actor = self.actor
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let stateBefore = try store.savedState()
        #expect(stateBefore.routeGroups.count == 2)
        let targetID = try #require(stateBefore.routeGroupID(forWorkoutID: familyA[0].id))
        let sourceID = try #require(stateBefore.routeGroupID(forWorkoutID: familyB[0].id))

        let newcomer = loopRuns(
            sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let (result, _) = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }

        #expect(result.joinedCount == 1)
        let state = try store.savedState()
        #expect(
            state.routeGroups.count == 1,
            "merged-away source group resurrected by the pass's pre-await list"
        )
        #expect(state.routeGroups[0].id == targetID)
        #expect(state.routeGroupMemberIDs(groupID: targetID).count == 5)
        #expect(!(state.routeGroupAssignments.contains { $0.groupID == sourceID }))
    }

    /// #200: a merge committed inside the assignment window re-ranks the
    /// merge target's representative against the source's. The pass's
    /// pre-merge summary must not overwrite a merged-in representative that
    /// ranks higher.
    @Test func testMergedInRepresentativeInsideAssignmentWindowSurvivesFinalWrite() async throws {
        let actor = self.actor
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        // A finer step gives more route points, so this family's representative ranks above A's.
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5, stepMeters: 10)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let before = try store.savedState()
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

        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(
            state.routeGroups[0].representativeSummary?.workoutID == sourceSummary.workoutID,
            "the pass overwrote the merged-in, higher-ranked representative with its pre-merge summary"
        )
    }

    /// A pin on the merge target outranks any summary: the pin and its
    /// summary survive both the merge and the pass's final write.
    @Test func testPinnedRepresentativeWinsOverMergedInRepresentativeInsideAssignmentWindow() async throws {
        let actor = self.actor
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 1_250, count: 2, latitude: 38.5, stepMeters: 10)
        try await addAll(familyA + familyB)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB).map(\.id))

        let before = try store.savedState()
        let targetID = try #require(before.routeGroupID(forWorkoutID: familyA[0].id))
        let sourceID = try #require(before.routeGroupID(forWorkoutID: familyB[0].id))
        try await actor.pinRouteGroupRepresentative(groupID: targetID, workoutID: familyA[1].id)

        let newcomer = loopRuns(sideMeters: 1_250, count: 1, latitude: 37.0, firstDayOffset: 5)[0]
        try await actor.addWorkout(newcomer, select: false)
        _ = try await runAssignmentPass(for: newcomer.id) {
            try await actor.mergeRouteGroups(sourceID: sourceID, into: targetID)
        }

        let state = try store.savedState()
        #expect(state.routeGroups.count == 1)
        #expect(state.routeGroups[0].pinnedRepresentativeWorkoutID == familyA[1].id)
        #expect(state.routeGroups[0].representativeSummary?.workoutID == familyA[1].id)
    }


    /// Two assignment passes can overlap: one fires un-awaited after every
    /// import commit, and both hop off the actor at the matching pass.
    /// Whichever resumes last must not replace the group list with its own
    /// pre-await output — groups the other pass created survive, and their
    /// member records (already current-version) are not re-decided.
    @Test func testOverlappingAssignmentPassesKeepEachOthersGroups() async throws {
        let actor = self.actor
        let family = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        try await addAll(family)
        _ = try await actor.assignRouteGroups(for: family.map(\.id))
        let familyGroupID = try #require(try store.savedState().routeGroups.first?.id)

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
        let state = try store.savedState()
        #expect(
            state.routeGroups.count == 2,
            "group created by the overlapping pass is discarded by the last write"
        )
        #expect(
            state.routeGroupID(forWorkoutID: newcomer2.id) != nil,
            "overlapping pass's assignment discarded"
        )
        #expect(state.routeGroupMemberIDs(groupID: familyGroupID).count == 3)
        #expect(result1.groups == state.routeGroups)
    }

    /// A merge committed inside the window whose **source** is the group the
    /// pass is matching into must not be undone, and the workout the pass
    /// matched into the source lands in the merge target on the pass's own
    /// write — where the user put its siblings — instead of waiting a pass
    /// in the backlog (#164). The merged-away source is not resurrected by
    /// the pass's pre-await group list, and the target keeps its name and
    /// pin.
    @Test func testNewcomerMatchedIntoGroupMergedAwayInsideAssignmentWindowLandsInMergeTarget() async throws {
        let actor = self.actor
        let familyS = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyT = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        try await addAll(familyS + familyT)
        _ = try await actor.assignRouteGroups(for: (familyS + familyT).map(\.id))

        let stateBefore = try store.savedState()
        let sourceID = try #require(stateBefore.routeGroupID(forWorkoutID: familyS[0].id))
        let targetID = try #require(stateBefore.routeGroupID(forWorkoutID: familyT[0].id))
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

        let state = try store.savedState()
        #expect(
            state.routeGroups.first { $0.id == sourceID } == nil,
            "merged-away source group resurrected by the pass's pre-await list"
        )
        let record = try #require(
            state.routeGroupAssignment(forWorkoutID: newcomer.id),
            "newcomer matched into the merged-away source was left in the backlog"
        )
        #expect(record.groupID == targetID, "newcomer did not follow the merge")
        let target = try #require(state.routeGroups.first { $0.id == targetID })
        #expect(target.name == "Target Route")
        #expect(target.pinnedRepresentativeWorkoutID == familyT[1].id)
        #expect(target.representativeSummary?.workoutID == familyT[1].id)
        #expect(state.routeGroupMemberIDs(groupID: targetID).count == 5)
        assertEveryAssignmentReferencesAGroup(state)
        #expect(result.groups == state.routeGroups)
    }

    /// Chained merges inside one window — the matched group into B, then B
    /// into C — resolve through the journal to the surviving end of the
    /// chain. An unpinned target adopts the pass's source summary when the
    /// newcomer outranks the target's representative, the same rule
    /// `mergeRouteGroups` applies, so the representative is right on the
    /// first write too.
    @Test func testNewcomerFollowsChainedMergesInsideAssignmentWindow() async throws {
        let actor = self.actor
        let familyA = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyB = loopRuns(sideMeters: 900, count: 2, latitude: 38.5)
        let familyC = loopRuns(sideMeters: 1_100, count: 2, latitude: 40.0)
        try await addAll(familyA + familyB + familyC)
        _ = try await actor.assignRouteGroups(for: (familyA + familyB + familyC).map(\.id))

        let stateBefore = try store.savedState()
        let groupA = try #require(stateBefore.routeGroupID(forWorkoutID: familyA[0].id))
        let groupB = try #require(stateBefore.routeGroupID(forWorkoutID: familyB[0].id))
        let groupC = try #require(stateBefore.routeGroupID(forWorkoutID: familyC[0].id))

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

        let state = try store.savedState()
        #expect(state.routeGroups.map(\.id) == [groupC])
        #expect(state.routeGroupID(forWorkoutID: newcomer.id) == groupC)
        #expect(state.routeGroupMemberIDs(groupID: groupC).count == 7)
        #expect(
            state.routeGroups.first { $0.id == groupC }?.representativeSummary?.workoutID == newcomer.id,
            "unpinned merge target was not re-ranked against the redirected newcomer"
        )
        assertEveryAssignmentReferencesAGroup(state)
        #expect(result.groups == state.routeGroups)
    }

    /// When the merge target is itself gone by the final write — here
    /// emptied by deliberate removals inside the same window — there is no
    /// surviving group to follow the merge into, so the newcomer falls back
    /// to record *absence*: the backlog marker, not an evaluated-nil
    /// "deliberately ungrouped" record, and the next pass re-matches it.
    @Test func testNewcomerFallsBackToBacklogWhenMergeTargetIsGoneByFinalWrite() async throws {
        let actor = self.actor
        let familyS = loopRuns(sideMeters: 1_250, count: 2, latitude: 37.0)
        let familyT = loopRuns(sideMeters: 900, count: 1, latitude: 38.5)
        try await addAll(familyS + familyT)
        _ = try await actor.assignRouteGroups(for: (familyS + familyT).map(\.id))

        let stateBefore = try store.savedState()
        let sourceID = try #require(stateBefore.routeGroupID(forWorkoutID: familyS[0].id))
        let targetID = try #require(stateBefore.routeGroupID(forWorkoutID: familyT[0].id))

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

        let state = try store.savedState()
        #expect(state.routeGroups.first { $0.id == sourceID } == nil)
        #expect(state.routeGroups.first { $0.id == targetID } == nil)
        #expect(
            state.routeGroupAssignment(forWorkoutID: newcomer.id) == nil,
            Comment(
                rawValue: "newcomer with no surviving merge target must fall back to record "
                    + "absence (the backlog marker), not keep any record"
            )
        )
        assertEveryAssignmentReferencesAGroup(state)
        #expect(result.groups == state.routeGroups)

        // Self-healing: with no interference, the next pass picks the
        // newcomer out of the backlog and gives it a record.
        _ = try await actor.assignRouteGroups(for: [newcomer.id])
        #expect(
            try store.savedState().routeGroupAssignment(forWorkoutID: newcomer.id) != nil,
            "backlogged newcomer is not re-assigned by the next pass"
        )
    }

    private func assertEveryAssignmentReferencesAGroup(
        _ state: WorkoutLibraryState,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let groupIDs = Set(state.routeGroups.map(\.id))
        for assignment in state.routeGroupAssignments {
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
        let existingGroupID = try #require(try store.savedState().routeGroups.first?.id)

        let newcomer = loopRuns(
            sideMeters: 900, count: 1, latitude: 40.5, firstDayOffset: 5
        )[0]
        try await actor.addWorkout(newcomer, select: false)

        let result = try await actor.assignRouteGroups(for: [newcomer.id])
        #expect(result.createdCount == 1)

        let state = try store.savedState()
        #expect(state.routeGroups.count == 2)
        let createdGroup = try #require(state.routeGroups.first { $0.id != existingGroupID })
        #expect(state.routeGroupMemberIDs(groupID: createdGroup.id) == [newcomer.id])
        // The result reports the persisted groups; the encoder stores them
        // UUID-sorted while the in-memory list appends the created group,
        // so compare order-insensitively.
        #expect(
            result.groups.sorted { $0.id.uuidString < $1.id.uuidString } == state.routeGroups.sorted { $0.id.uuidString < $1.id.uuidString },
            "the pass result reports the persisted groups"
        )
    }

    /// Runs one assignment pass whose representative loader suspends at the
    /// injected seam. The pass is directly awaited; `interleave` runs while
    /// that loader call is suspended so other actor work can commit before
    /// the pass resumes and writes its result.
    @discardableResult
    private func runAssignmentPass(
        for workoutID: UUID,
        interleaving interleave: @escaping @Sendable () async throws -> Void
    ) async throws -> (
        result: WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult,
        loaderCallCount: Int
    ) {
        let calls = LoaderCallCounter()
        let interleaveError = Mutex<(any Error)?>(nil)
        await actor.setRouteGroupRepresentativeLoaderSuspension {
            calls.increment()
            do {
                try await interleave()
            } catch {
                interleaveError.withLock { $0 = error }
            }
        }
        let result = try await actor.assignRouteGroups(for: [workoutID])
        if let error = interleaveError.withLock({ $0 }) {
            throw error
        }
        return (result, calls.value)
    }

    private final class LoaderCallCounter: Sendable {
        private let valueBox = Mutex(0)

        func increment() {
            valueBox.withLock { $0 += 1 }
        }

        var value: Int {
            valueBox.withLock { $0 }
        }
    }
}
