import Foundation
import Testing
@testable import RunPlayCore

/// Route-group state rules and the nil-marker semantics.
@Suite struct RouteGroupingStateTests {
    private func makeGroup(
        name: String? = nil,
        pin: UUID? = nil,
        summary: WorkoutRouteGroupSummary? = nil
    ) -> WorkoutRouteGroup {
        WorkoutRouteGroup(
            id: UUID(),
            name: name,
            pinnedRepresentativeWorkoutID: pin,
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

    @Test func testSettlingClearsPinAndSummaryThatLeftTheGroup() {
        let member = UUID()
        let leaver = UUID()
        let group = makeGroup(
            name: "Kept",
            pin: leaver,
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
        #expect(repaired?.pinnedRepresentativeWorkoutID == nil)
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
