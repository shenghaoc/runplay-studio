import Foundation
import Testing
@testable import RunPlayCore

/// Automatic route-group names: set once when a group is first saved,
/// carried across a re-cluster, and kept apart from user-assigned names.
@Suite struct RouteGroupMaterializedNameTests {
    private let service = RouteGroupingService()

    private func uuid(_ last: UInt8) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, last))
    }

    private func loop(
        id: UUID,
        bearingDegrees: Double,
        distanceMeters: Double = 1_200,
        name: String? = nil,
        derivedName: String? = nil
    ) -> WorkoutRouteGroup {
        var group = RouteGroupingFixtures.namingGroup(
            id: id,
            bearingDegrees: bearingDegrees,
            totalDistanceMeters: distanceMeters,
            date: RouteGroupingFixtures.epoch,
            name: name
        )
        group.derivedName = derivedName
        return group
    }

    private func materialized(_ groups: [WorkoutRouteGroup]) -> [UUID: WorkoutRouteGroup] {
        var copy = groups
        WorkoutRouteGroup.materializeDerivedNames(in: &copy)
        return Dictionary(uniqueKeysWithValues: copy.map { ($0.id, $0) })
    }

    private let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)

    // MARK: - Numbered names

    @Test func testGroupsWithTheSameBaseNameAreNumberedFromTwo() {
        var groups = [
            loop(id: uuid(3), bearingDegrees: 0),
            loop(id: uuid(1), bearingDegrees: 0, name: "Home"),
            loop(id: uuid(2), bearingDegrees: 90),
            loop(id: uuid(4), bearingDegrees: 0, distanceMeters: 5_000)
        ]
        WorkoutRouteGroup.materializeDerivedNames(in: &groups)
        #expect(groups.map(\.derivedName) == [base, base + " 2", base + " 3", "5.0 km Loop"])
        #expect(groups.map(\.displayName) == [base, "Home", base + " 3", "5.0 km Loop"])
    }

    @Test func testANewGroupTakesTheFirstNumberThatIsFree() {
        let stored = [base, base + " 3"].enumerated().map { index, name in
            loop(id: uuid(UInt8(10 + index)), bearingDegrees: 0, derivedName: name)
        }
        let result = materialized(stored + [loop(id: uuid(1), bearingDegrees: 0), loop(id: uuid(2), bearingDegrees: 0)])
        #expect(result[uuid(1)]?.derivedName == base + " 2")
        #expect(result[uuid(2)]?.derivedName == base + " 4")
    }

    /// A finish 90 m from the start closes a loop; one 110 m away does not.
    @Test(arguments: [(finishNorthMeters: 90.0, name: "5.0 km Loop"), (110.0, "5.0 km Route")])
    func testAFinishWithin100MetresOfTheStartIsALoop(finishNorthMeters: Double, name: String) {
        var group = loop(id: uuid(1), bearingDegrees: 0, distanceMeters: 5_000)
        group.representativeSummary?.facts.finishLatitude += finishNorthMeters / RouteGroupingFixtures.metersPerDegreeLatitude
        #expect(materialized([group])[uuid(1)]?.derivedName == name)
    }

    // MARK: - Set once

    /// A new representative, another group that leaves and a second pass
    /// must not move a stored name.
    @Test func testAStoredNameNeverChanges() throws {
        let named = materialized([loop(id: uuid(1), bearingDegrees: 0), loop(id: uuid(2), bearingDegrees: 0)])
        var second = try #require(named[uuid(2)])
        #expect(second.derivedName == base + " 2")

        second.representativeSummary = loop(id: uuid(9), bearingDegrees: 0, distanceMeters: 5_000).representativeSummary
        #expect(materialized([second])[uuid(2)]?.derivedName == base + " 2")
    }

    @Test func testClearingARenameReturnsTheAutomaticName() throws {
        var group = try #require(materialized([loop(id: uuid(1), bearingDegrees: 0)])[uuid(1)])
        group.name = "Canal Loop"
        #expect(group.displayName == "Canal Loop")
        #expect(materialized([group])[uuid(1)]?.derivedName == base)

        group.name = nil
        #expect(group.displayName == base)
    }

    @Test func testAGroupWithoutARepresentativeHasNoAutomaticName() throws {
        let bare = try #require(materialized([WorkoutRouteGroup(id: uuid(1))])[uuid(1)])
        #expect(bare.derivedName == nil)
        #expect(bare.displayName == "Route")
    }

    // MARK: - Persistence

    @Test func testSettlingRouteGroupsMaterializesDerivedName() {
        let workoutID = uuid(9)
        var group = loop(id: uuid(1), bearingDegrees: 0)
        group.representativeSummary?.workoutID = workoutID
        var state = WorkoutLibraryState(
            workoutIDs: [workoutID],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: group.id)
            ]
        )
        state.settleRouteGroups()
        #expect(
            state.routeGroups.first?.derivedName == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
        )
    }

    // MARK: - Re-cluster carry-over

    @Test func testReclusterCarriesTheDerivedName() throws {
        let runs = (0..<2).map { RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        var previous = try #require(try service.recluster(workouts: runs, policy: .default).groups.first)
        previous.derivedName = "5.0 km Loop (NE)"

        let result = try service.recluster(workouts: runs, previousGroups: [previous], policy: .default)

        #expect(result.groups.count == 1)
        #expect(result.groups[0].id != previous.id, "re-cluster mints new ids")
        #expect(result.groups[0].derivedName == "5.0 km Loop (NE)")
        #expect(result.groups[0].name == nil)
    }

    /// Two previous groups collapse into one new group: the one contributing
    /// more members wins, even though the other has the smaller id.
    @Test func testMergeCollisionKeepsTheLargestContributorsNames() throws {
        let runs = (0..<3).map { RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let small = WorkoutRouteGroup(
            id: uuid(1),
            name: "Small",
            representativeSummary: WorkoutRouteGroupSummary(
                workoutID: runs[0].id,
                startDate: nil,
                facts: RouteGroupingRouteFacts(workout: runs[0])
            ),
            derivedName: "Small derived"
        )
        let large = WorkoutRouteGroup(
            id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
            name: "Large",
            representativeSummary: WorkoutRouteGroupSummary(
                workoutID: runs[1].id,
                startDate: nil,
                facts: RouteGroupingRouteFacts(workout: runs[1])
            ),
            derivedName: "Large derived"
        )
        let previousAssignments = [
            WorkoutRouteGroupAssignment(workoutID: runs[0].id, groupID: small.id),
            WorkoutRouteGroupAssignment(workoutID: runs[1].id, groupID: large.id),
            WorkoutRouteGroupAssignment(workoutID: runs[2].id, groupID: large.id)
        ]

        let result = try service.recluster(
            workouts: runs,
            previousGroups: [small, large],
            previousAssignments: previousAssignments,
            policy: .default
        )

        #expect(result.groups.count == 1)
        #expect(result.groups[0].name == "Large")
        #expect(result.groups[0].derivedName == "Large derived")
    }

    /// Equal contributions: the previous group whose members start earliest
    /// wins, again regardless of id order.
    @Test func testMergeCollisionTieGoesToTheEarliestStart() throws {
        let runs = (0..<2).map { RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        func previous(_ id: UUID, _ name: String, reference: RunWorkout) -> WorkoutRouteGroup {
            WorkoutRouteGroup(
                id: id,
                name: name,
                representativeSummary: WorkoutRouteGroupSummary(
                    workoutID: reference.id,
                    startDate: nil,
                    facts: RouteGroupingRouteFacts(workout: reference)
                )
            )
        }
        let later = previous(uuid(1), "Later", reference: runs[1])
        let earlier = previous(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!, "Earlier", reference: runs[0])

        let result = try service.recluster(
            workouts: runs,
            previousGroups: [later, earlier],
            previousAssignments: [
                WorkoutRouteGroupAssignment(workoutID: runs[0].id, groupID: earlier.id),
                WorkoutRouteGroupAssignment(workoutID: runs[1].id, groupID: later.id)
            ],
            policy: .default
        )

        #expect(result.groups.count == 1)
        #expect(result.groups[0].name == "Earlier")
    }
}
