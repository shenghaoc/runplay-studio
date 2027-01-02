import Foundation
import Testing
@testable import RunPlayCore

/// Route-group state rules and the nil-marker semantics.
@Suite struct RouteGroupingStateTests {
    private func makeGroup(
        name: String? = nil,
        summary: WorkoutRouteGroupSummary? = nil
    ) -> WorkoutRouteGroup {
        WorkoutRouteGroup(
            id: UUID(),
            name: name,
            representativeSummary: summary
        )
    }

    private func emptySummary(workoutID: UUID) -> WorkoutRouteGroupSummary {
        WorkoutRouteGroupSummary(
            workoutID: workoutID,
            startDate: nil,
            facts: RouteGroupingRouteFacts(
                minLatitude: 0, maxLatitude: 0,
                minLongitude: 0, maxLongitude: 0,
                startLatitude: 0, startLongitude: 0,
                finishLatitude: 0, finishLongitude: 0,
                totalDistanceMeters: 5_000,
                routePointCount: 250,
                discardedCoordinatePointCount: 0
            )
        )
    }

    /// A collection saved on a source group follows the merge into the
    /// target, so reopening it filters by the surviving group rather than
    /// falling back to Any Route.
    @Test func testMergingRouteGroupsRewritesSavedCollectionRouteFilter() throws {
        let source = makeGroup(name: "A")
        let target = makeGroup(name: "B")
        let collection = WorkoutSmartCollection(
            name: "A runs",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(route: .group(source.id))
            )
        )
        var state = WorkoutLibraryState(
            smartCollections: [collection],
            routeGroups: [source, target]
        )

        try WorkoutLibraryStateEdits.mergeRouteGroups(
            sourceID: source.id,
            into: target.id,
            in: &state
        )

        #expect(
            try #require(state.smartCollections.first).query.filter.route == WorkoutLibraryRouteFilter.group(target.id)
        )
    }

    // MARK: - Undo

    private func summary(_ workoutID: UUID, points: Int) -> WorkoutRouteGroupSummary {
        WorkoutRouteGroupSummary(
            workoutID: workoutID,
            startDate: nil,
            facts: RouteGroupingRouteFacts(
                minLatitude: 0, maxLatitude: 0,
                minLongitude: 0, maxLongitude: 0,
                startLatitude: 0, startLongitude: 0,
                finishLatitude: 0, finishLongitude: 0,
                totalDistanceMeters: 5_000,
                routePointCount: points,
                discardedCoordinatePointCount: 0
            )
        )
    }

    /// Two routes with a saved collection each. The first has two runs, and
    /// its representative outranks the one of the second, so a merge into the
    /// second changes that too.
    private struct TwoRoutes {
        let source: WorkoutRouteGroup
        let target: WorkoutRouteGroup
        var state: WorkoutLibraryState
    }

    private func twoRoutes() -> TwoRoutes {
        let runs = (0..<3).map { _ in UUID() }
        let source = makeGroup(name: "A", summary: summary(runs[0], points: 300))
        let target = makeGroup(name: "B", summary: summary(runs[2], points: 200))
        var state = WorkoutLibraryState(
            workoutIDs: runs,
            smartCollections: [source, target].map { group in
                WorkoutSmartCollection(
                    name: group.displayName,
                    query: WorkoutLibrarySavedQuery(filter: WorkoutLibraryFilter(route: .group(group.id)))
                )
            },
            routeGroups: [source, target],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: runs[0], groupID: source.id),
                WorkoutRouteGroupAssignment(workoutID: runs[1], groupID: source.id),
                WorkoutRouteGroupAssignment(workoutID: runs[2], groupID: target.id)
            ]
        )
        state.sortRouteGroupAssignmentsDeterministically()
        return TwoRoutes(source: source, target: target, state: state)
    }

    @Test func testUndoingAMergePutsEverythingBack() throws {
        let library = twoRoutes()
        var state = library.state
        let merge = try WorkoutLibraryStateEdits.mergeRouteGroups(
            sourceID: library.source.id, into: library.target.id, in: &state
        )
        #expect(state.routeGroups.map(\.representativeSummary) == [library.source.representativeSummary])

        try WorkoutLibraryStateEdits.undoRouteGroupMerge(merge, in: &state) { _, _ in nil }

        #expect(state == library.state)
    }

    /// A new name, and a run that joined, came after the merge. They stay.
    @Test func testUndoingAMergeKeepsLaterChanges() throws {
        let library = twoRoutes()
        var state = library.state
        let merge = try WorkoutLibraryStateEdits.mergeRouteGroups(
            sourceID: library.source.id, into: library.target.id, in: &state
        )
        try WorkoutLibraryStateEdits.renameRouteGroup(id: library.target.id, name: "Lake", in: &state)
        let joiner = UUID()
        state.workoutIDs.append(joiner)
        state.setRouteGroupAssignment(WorkoutRouteGroupAssignment(workoutID: joiner, groupID: library.target.id))
        state.routeGroups[0].representativeSummary = summary(joiner, points: 400)

        try WorkoutLibraryStateEdits.undoRouteGroupMerge(merge, in: &state) { _, _ in nil }

        #expect(state.routeGroups.map(\.name) == ["A", "Lake"])
        #expect(state.routeGroups[1].representativeSummary?.workoutID == joiner)
        #expect(state.routeGroupID(forWorkoutID: joiner) == library.target.id)
    }

    /// A run that joined after the merge did not outrank the representative of
    /// the merged-away route, but it outranks the target's own.
    @Test func testUndoingAMergeRanksARunThatJoinedSince() throws {
        let library = twoRoutes()
        var state = library.state
        let merge = try WorkoutLibraryStateEdits.mergeRouteGroups(
            sourceID: library.source.id, into: library.target.id, in: &state
        )
        let joiner = UUID()
        state.workoutIDs.append(joiner)
        state.setRouteGroupAssignment(WorkoutRouteGroupAssignment(workoutID: joiner, groupID: library.target.id))

        let own = try #require(library.target.representativeSummary?.workoutID)
        try WorkoutLibraryStateEdits.undoRouteGroupMerge(merge, in: &state) { ids, _ in
            #expect(Set(ids) == [own, joiner])
            return summary(joiner, points: 250)
        }

        #expect(state.routeGroups[1].representativeSummary?.workoutID == joiner)
        #expect(state.routeGroups[0] == library.source)
    }

    @Test func testAMergeThatNoLongerMatchesIsNotUndone() throws {
        let library = twoRoutes()
        var state = library.state
        let merge = try WorkoutLibraryStateEdits.mergeRouteGroups(
            sourceID: library.source.id, into: library.target.id, in: &state
        )
        let moved = try #require(merge.movedWorkoutIDs.first)
        state.routeGroupAssignments.removeAll { $0.workoutID == moved }
        let changed = state

        #expect(throws: WorkoutLibraryStoreError.self) {
            try WorkoutLibraryStateEdits.undoRouteGroupMerge(merge, in: &state) { _, _ in nil }
        }
        #expect(state == changed)
    }

    /// The last run of a route, its representative, and another run.
    @Test(arguments: [[2], [0], [1], [0, 1]])
    func testUndoingRemovalsPutsEverythingBack(indices: [Int]) throws {
        let library = twoRoutes()
        var state = library.state
        let runs = [
            try #require(library.source.representativeSummary?.workoutID),
            try #require(state.routeGroupMemberIDs(groupID: library.source.id).first {
                $0 != library.source.representativeSummary?.workoutID
            }),
            try #require(library.target.representativeSummary?.workoutID)
        ]
        var removals: [RouteGroupRemoval] = []
        for index in indices {
            let removal = WorkoutLibraryStateEdits.removeWorkoutFromRouteGroup(workoutID: runs[index], in: &state) { ids, _ in
                ids.first.map { summary($0, points: 100) }
            }
            removals.append(try #require(removal))
        }
        #expect(state != library.state)

        for removal in removals.reversed() {
            try WorkoutLibraryStateEdits.undoRouteGroupRemoval(removal, in: &state)
        }

        #expect(state == library.state)
    }

    // MARK: - Settling

    @Test func testSettlingDropsEmptyGroupsAndAssignmentsToMissingGroups() {
        let member = UUID()
        let stray = UUID()
        let group = makeGroup(summary: emptySummary(workoutID: member))
        let emptiedGroup = makeGroup()
        var state = WorkoutLibraryState(
            workoutIDs: [member, stray],
            routeGroups: [group, emptiedGroup],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: member, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: stray, groupID: UUID())
            ]
        )

        state.settleRouteGroups()

        // Compared by id: settling also materializes the kept group's derived name.
        #expect(
            state.routeGroups.map(\.id) == [group.id],
            "a group with no members is removed"
        )
        #expect(state.routeGroupAssignments.count == 1)
        #expect(state.routeGroupAssignment(forWorkoutID: stray) == nil, "the nil marker: absence means pending")
    }

    @Test func testSettlingClearsASummaryThatLeftTheGroup() {
        let member = UUID()
        let leaver = UUID()
        let group = makeGroup(
            name: "Kept",
            summary: emptySummary(workoutID: leaver)
        )
        var state = WorkoutLibraryState(
            workoutIDs: [member, leaver],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: member, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: leaver, groupID: nil)
            ]
        )

        state.settleRouteGroups()

        let repaired = state.routeGroups.first { $0.id == group.id }
        #expect(repaired != nil)
        #expect(repaired?.representativeSummary == nil)
        // The group still has a member, so it survives with a pending
        // representative refresh.
        #expect(state.routeGroupMemberIDs(groupID: group.id) == [member])
    }

    // MARK: - Assignment record semantics

    @Test func testSetRouteGroupAssignmentReplacesExistingRecord() {
        let workout = UUID()
        let groupA = UUID()
        let groupB = UUID()
        var state = WorkoutLibraryState(
            workoutIDs: [workout],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workout, groupID: groupA)
            ]
        )

        state.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: groupB))

        #expect(state.routeGroupAssignments.count == 1)
        #expect(state.routeGroupID(forWorkoutID: workout) == groupB)
        // A nil-group record is meaningful and persists.
        state.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: nil))
        #expect(state.routeGroupAssignments.count == 1)
        #expect(state.routeGroupID(forWorkoutID: workout) == nil)
    }
}

/// All Runs route filter evaluation.
@Suite struct RouteGroupingQueryFilterTests {
    private func entry(_ id: UUID, groupID: UUID?) -> WorkoutLibraryEntry {
        WorkoutLibraryEntry.make(
            from: WorkoutSummary(RunWorkout(id: id, routePoints: [])),
            libraryIndex: 0,
            isFavorite: false,
            routeGroupID: groupID
        )
    }

    @Test func testRouteFilterMatching() {
        let group = UUID()
        let grouped = entry(UUID(), groupID: group)
        let ungrouped = entry(UUID(), groupID: nil)
        let other = entry(UUID(), groupID: UUID())

        #expect(WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .anyRoute))
        #expect(WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .anyRoute))

        #expect(WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .ungroupedOnly))
        #expect(!WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .ungroupedOnly))

        #expect(WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .group(group)))
        #expect(!WorkoutLibraryQueryService.matchesRouteFilter(entry: other, filter: .group(group)))
        #expect(!WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .group(group)))
    }


    @Test func testSavedQueryFilterRoundTripsRoute() throws {
        let group = UUID()
        let filter = WorkoutLibraryFilter(route: .group(group))
        let data = try JSONEncoder().encode(filter)
        let decoded = try JSONDecoder().decode(WorkoutLibraryFilter.self, from: data)
        #expect(decoded.route == .group(group))

        let any = WorkoutLibraryFilter()
        let anyData = try JSONEncoder().encode(any)
        let anyDecoded = try JSONDecoder().decode(WorkoutLibraryFilter.self, from: anyData)
        #expect(anyDecoded.route == .anyRoute)
        #expect(anyDecoded.isDefault)
    }

    @Test func testActiveFilterCountIncludesRoute() {
        #expect(WorkoutLibraryFilter(route: .ungroupedOnly).activeFilterCount == 1)
        #expect(WorkoutLibraryFilter().activeFilterCount == 0)
        #expect(!WorkoutLibraryFilter(route: .group(UUID())).isDefault)
    }
}
