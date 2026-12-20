import Foundation
import Testing
@testable import RunPlayCore

/// Route-group manifest persistence, repair, and the nil-marker semantics.
@Suite struct RouteGroupingManifestTests {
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

    // MARK: - Migration


    @Test func testRouteGroupsRoundTripThroughJSON() throws {
        let workoutA = UUID()
        let workoutB = UUID()
        let group = makeGroup(
            name: "River Loop",
            pin: workoutB,
            summary: emptySummary(workoutID: workoutB)
        )
        let manifest = WorkoutLibraryManifest(
            workoutIDs: [workoutA, workoutB],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workoutA, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: workoutB, groupID: nil)
            ]
        )

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(WorkoutLibraryManifest.self, from: data)

        #expect(decoded.routeGroups == [group])
        #expect(decoded.routeGroupAssignments.count == 2)
        #expect(decoded.routeGroupID(forWorkoutID: workoutA) == group.id)
        #expect(decoded.routeGroupID(forWorkoutID: workoutB) == nil)
        #expect(decoded.routeGroupMemberIDs(groupID: group.id) == [workoutA])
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
        var manifest = WorkoutLibraryManifest(
            smartCollections: [collection],
            routeGroups: [source, target]
        )

        try WorkoutLibraryManifestEdits.mergeRouteGroups(
            sourceID: source.id,
            into: target.id,
            in: &manifest
        )

        #expect(
            try #require(manifest.smartCollections.first).query.filter.route == WorkoutLibraryRouteFilter.group(target.id)
        )
    }

    // MARK: - Repair

    @Test func testRepairDropsAssignmentsForMissingWorkoutsAndEmptyGroups() {
        let present = UUID()
        let deleted = UUID()
        let group = makeGroup(summary: emptySummary(workoutID: present))
        let emptiedGroup = makeGroup()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [present],
            routeGroups: [group, emptiedGroup],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: present, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: deleted, groupID: emptiedGroup.id)
            ]
        )

        manifest.normalizeForPersistence()

        // Compared by id: repair also materializes the kept group's derived name.
        #expect(
            manifest.routeGroups.map(\.id) == [group.id],
            "a group with no surviving members is removed"
        )
        #expect(manifest.routeGroupAssignments.count == 1)
        #expect(manifest.routeGroupAssignment(forWorkoutID: deleted) == nil, "the nil marker: absence means pending")
    }

    @Test func testRepairClearsPinAndSummaryThatLeftTheGroup() {
        let member = UUID()
        let leaver = UUID()
        let group = makeGroup(
            name: "Kept",
            pin: leaver,
            summary: emptySummary(workoutID: leaver)
        )
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [member, leaver],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: member, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: leaver, groupID: nil)
            ]
        )

        manifest.normalizeForPersistence()

        let repaired = manifest.routeGroups.first { $0.id == group.id }
        #expect(repaired != nil)
        #expect(repaired?.pinnedRepresentativeWorkoutID == nil)
        #expect(repaired?.representativeSummary == nil)
        // The group still has a member, so it survives with a pending
        // representative refresh.
        #expect(manifest.routeGroupMemberIDs(groupID: group.id) == [member])
    }

    // MARK: - Assignment record semantics

    @Test func testSetRouteGroupAssignmentReplacesExistingRecord() {
        let workout = UUID()
        let groupA = UUID()
        let groupB = UUID()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [workout],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workout, groupID: groupA)
            ]
        )

        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: groupB))

        #expect(manifest.routeGroupAssignments.count == 1)
        #expect(manifest.routeGroupID(forWorkoutID: workout) == groupB)
        // A nil-group record is meaningful and persists.
        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: nil))
        #expect(manifest.routeGroupAssignments.count == 1)
        #expect(manifest.routeGroupID(forWorkoutID: workout) == nil)
    }
}

/// All Runs route filter evaluation.
@Suite struct RouteGroupingQueryFilterTests {
    private func entry(_ id: UUID, groupID: UUID?) -> WorkoutLibraryEntry {
        WorkoutLibraryEntry.make(
            from: WorkoutSummary(RunWorkout(id: id, routePoints: [])),
            manifestIndex: 0,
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
