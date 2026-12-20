import XCTest
@testable import RunPlayCore

/// Manifest schema v4 route-group persistence: migration, repair, and the
/// nil-marker semantics.
final class RouteGroupingManifestTests: XCTestCase {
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

    func testVersionThreeManifestDecodesWithEmptyRouteGroups() throws {
        let legacy = """
        {
          "version": 3,
          "workoutIDs": [],
          "tags": [],
          "tagAssignments": [],
          "smartCollections": []
        }
        """
        let decoded = try JSONDecoder().decode(WorkoutLibraryManifest.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.version, 3)
        XCTAssertTrue(decoded.routeGroups.isEmpty)
        XCTAssertTrue(decoded.routeGroupAssignments.isEmpty)

        var upgraded = decoded
        upgraded.upgradeSchemaVersionIfNeeded()
        XCTAssertEqual(upgraded.version, WorkoutLibraryManifest.currentVersion)
        XCTAssertEqual(WorkoutLibraryManifest.currentVersion, 4)
    }

    func testRouteGroupsRoundTripThroughJSON() throws {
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
                WorkoutRouteGroupAssignment(workoutID: workoutA, groupID: group.id, algorithmVersion: 1),
                WorkoutRouteGroupAssignment(workoutID: workoutB, groupID: nil, algorithmVersion: 1)
            ]
        )

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(WorkoutLibraryManifest.self, from: data)

        XCTAssertEqual(decoded.routeGroups, [group])
        XCTAssertEqual(decoded.routeGroupAssignments.count, 2)
        XCTAssertEqual(decoded.routeGroupID(forWorkoutID: workoutA), group.id)
        XCTAssertNil(decoded.routeGroupID(forWorkoutID: workoutB))
        XCTAssertEqual(decoded.routeGroupMemberIDs(groupID: group.id), [workoutA])
    }

    /// A collection saved on a source group follows the merge into the
    /// target, so reopening it filters by the surviving group rather than
    /// falling back to Any Route.
    func testMergingRouteGroupsRewritesSavedCollectionRouteFilter() throws {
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

        XCTAssertEqual(
            try XCTUnwrap(manifest.smartCollections.first).query.filter.route,
            WorkoutLibraryRouteFilter.group(target.id)
        )
    }

    // MARK: - Repair

    func testRepairDropsAssignmentsForMissingWorkoutsAndEmptyGroups() {
        let present = UUID()
        let deleted = UUID()
        let group = makeGroup(summary: emptySummary(workoutID: present))
        let emptiedGroup = makeGroup()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [present],
            routeGroups: [group, emptiedGroup],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: present, groupID: group.id, algorithmVersion: 1),
                WorkoutRouteGroupAssignment(workoutID: deleted, groupID: emptiedGroup.id, algorithmVersion: 1)
            ]
        )

        manifest.migrateToCurrentVersionIfNeeded()

        // Compared by id: repair also materializes the kept group's derived name.
        XCTAssertEqual(
            manifest.routeGroups.map(\.id),
            [group.id],
            "a group with no surviving members is removed"
        )
        XCTAssertEqual(manifest.routeGroupAssignments.count, 1)
        XCTAssertEqual(manifest.routeGroupAssignment(forWorkoutID: deleted), nil, "the nil marker: absence means pending")
    }

    func testRepairClearsPinAndSummaryThatLeftTheGroup() {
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
                WorkoutRouteGroupAssignment(workoutID: member, groupID: group.id, algorithmVersion: 1),
                WorkoutRouteGroupAssignment(workoutID: leaver, groupID: nil, algorithmVersion: 1)
            ]
        )

        manifest.migrateToCurrentVersionIfNeeded()

        let repaired = manifest.routeGroups.first { $0.id == group.id }
        XCTAssertNotNil(repaired)
        XCTAssertNil(repaired?.pinnedRepresentativeWorkoutID)
        XCTAssertNil(repaired?.representativeSummary)
        // The group still has a member, so it survives with a pending
        // representative refresh.
        XCTAssertEqual(manifest.routeGroupMemberIDs(groupID: group.id), [member])
    }

    // MARK: - Assignment record semantics

    func testSetRouteGroupAssignmentReplacesExistingRecord() {
        let workout = UUID()
        let groupA = UUID()
        let groupB = UUID()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [workout],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workout, groupID: groupA, algorithmVersion: 1)
            ]
        )

        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: groupB,
            algorithmVersion: 2
        ))

        XCTAssertEqual(manifest.routeGroupAssignments.count, 1)
        XCTAssertEqual(manifest.routeGroupID(forWorkoutID: workout), groupB)
        // A nil-group record is meaningful and persists.
        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workout,
            groupID: nil,
            algorithmVersion: 2
        ))
        XCTAssertEqual(manifest.routeGroupAssignments.count, 1)
        XCTAssertNil(manifest.routeGroupID(forWorkoutID: workout))
    }
}

/// All Runs route filter evaluation.
final class RouteGroupingQueryFilterTests: XCTestCase {
    private func entry(_ id: UUID, groupID: UUID?) -> WorkoutLibraryEntry {
        WorkoutLibraryEntry.make(
            from: WorkoutSummary(RunWorkout(id: id, routePoints: [])),
            manifestIndex: 0,
            isFavorite: false,
            routeGroupID: groupID
        )
    }

    func testRouteFilterMatching() {
        let group = UUID()
        let grouped = entry(UUID(), groupID: group)
        let ungrouped = entry(UUID(), groupID: nil)
        let other = entry(UUID(), groupID: UUID())

        XCTAssertTrue(WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .anyRoute))
        XCTAssertTrue(WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .anyRoute))

        XCTAssertTrue(WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .ungroupedOnly))
        XCTAssertFalse(WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .ungroupedOnly))

        XCTAssertTrue(WorkoutLibraryQueryService.matchesRouteFilter(entry: grouped, filter: .group(group)))
        XCTAssertFalse(WorkoutLibraryQueryService.matchesRouteFilter(entry: other, filter: .group(group)))
        XCTAssertFalse(WorkoutLibraryQueryService.matchesRouteFilter(entry: ungrouped, filter: .group(group)))
    }

    func testSavedQueryFilterDecodesLegacyJSONWithoutRouteField() throws {
        // Saved queries from before the route filter have no "route" key;
        // decoding must fall back to Any Route instead of failing.
        let filter = WorkoutLibraryFilter(favorite: .favoritesOnly)
        let data = try JSONEncoder().encode(filter)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "route")
        let legacyData = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(WorkoutLibraryFilter.self, from: legacyData)
        XCTAssertEqual(decoded.route, .anyRoute)
        XCTAssertEqual(decoded.favorite, .favoritesOnly)
    }

    func testSavedQueryFilterRoundTripsRoute() throws {
        let group = UUID()
        let filter = WorkoutLibraryFilter(route: .group(group))
        let data = try JSONEncoder().encode(filter)
        let decoded = try JSONDecoder().decode(WorkoutLibraryFilter.self, from: data)
        XCTAssertEqual(decoded.route, .group(group))

        let any = WorkoutLibraryFilter()
        let anyData = try JSONEncoder().encode(any)
        let anyDecoded = try JSONDecoder().decode(WorkoutLibraryFilter.self, from: anyData)
        XCTAssertEqual(anyDecoded.route, .anyRoute)
        XCTAssertTrue(anyDecoded.isDefault)
    }

    func testActiveFilterCountIncludesRoute() {
        XCTAssertEqual(WorkoutLibraryFilter(route: .ungroupedOnly).activeFilterCount, 1)
        XCTAssertEqual(WorkoutLibraryFilter().activeFilterCount, 0)
        XCTAssertFalse(WorkoutLibraryFilter(route: .group(UUID())).isDefault)
    }
}
