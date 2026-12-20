import Foundation
import Testing
@testable import RunPlayCore

/// Materialized derived route-group names (issue #134): decided once when a
/// group is first persisted, frozen afterwards, carried across a re-cluster,
/// and kept apart from user-assigned names.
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

    private func displayNames(_ groups: [WorkoutRouteGroup]) -> [UUID: String] {
        WorkoutRouteGroup.derivedDisplayNames(
            for: groups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
    }

    // MARK: - Migration

    /// First load of a manifest that predates the field must persist exactly
    /// the names its surfaces were already showing for unnamed groups, and
    /// give every group — user-named ones too — a distinct derived name.
    @Test func testMigrationPersistsTheNamesAlreadyShownAndEveryDerivedNameIsDistinct() throws {
        let seed: UInt64 = 7
        let population = RouteGroupingFixtures.derivedNamePopulation(seed: seed, count: 300)
        let shownBefore = displayNames(population)
        let migrated = materialized(population)

        for group in population where (group.name ?? "").isEmpty {
            #expect(
                migrated[group.id]?.derivedName == shownBefore[group.id],
                "seed \(seed): migration renamed an unnamed group"
            )
        }
        let derived = migrated.values.compactMap(\.derivedName)
        #expect(derived.count == population.count, "seed \(seed): every group is materialized")
        #expect(Set(derived).count == derived.count, "seed \(seed): derived names collide")
        // Surfaces show the same names after migration as before it.
        #expect(displayNames(Array(migrated.values)) == shownBefore, "seed \(seed)")
    }

    @Test func testMaterializationIsIdempotentAndOrderIndependent() {
        let population = RouteGroupingFixtures.derivedNamePopulation(seed: 21, count: 300)
        let once = materialized(population)
        let twice = materialized(Array(once.values))
        #expect(once == twice)
        #expect(materialized(population.reversed()) == once)
    }

    // MARK: - Frozen after creation

    /// A representative change — here the quality rule picking a member
    /// that points the other way — must not move a stored name.
    @Test func testStoredNameIgnoresRepresentativeChange() throws {
        let group = try #require(
            materialized([
            loop(id: uuid(1), bearingDegrees: 45),
            loop(id: uuid(2), bearingDegrees: 90)
        ])[uuid(1)]
        )
        let stored = try #require(group.derivedName)
        #expect(stored.hasSuffix("(NE)"), "got \(stored)")

        var reversed = group
        reversed.representativeSummary = loop(id: uuid(9), bearingDegrees: 225).representativeSummary
        #expect(displayNames([reversed, loop(id: uuid(2), bearingDegrees: 90)])[group.id] == stored)
        #expect(materialized([reversed])[group.id]?.derivedName == stored)
    }

    /// A newcomer refines around the names already shown; the name the user
    /// has learned stays bare.
    @Test func testNewcomerRefinesAroundAStoredName() throws {
        let existing = try #require(materialized([loop(id: uuid(1), bearingDegrees: 0)])[uuid(1)])
        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
        #expect(existing.derivedName == base)

        let after = materialized([existing, loop(id: uuid(2), bearingDegrees: 90)])
        #expect(after[uuid(1)]?.derivedName == base, "the stored name never moves")
        #expect(after[uuid(2)]?.derivedName == base + " (E)")

        // Same answer on the read path before the newcomer is persisted.
        #expect(displayNames([existing, loop(id: uuid(2), bearingDegrees: 90)])[uuid(2)] == base + " (E)")
    }

    /// A newcomer whose whole compass ladder is taken falls through to its
    /// id digest rather than duplicating a stored name.
    @Test func testNewcomerFallsThroughToDigestWhenEveryCompassRungIsTaken() throws {
        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
        let occupants = [base, base + " (N)", base + " (NNE)"].enumerated().map { index, name in
            loop(id: uuid(UInt8(10 + index)), bearingDegrees: 200, distanceMeters: 1_200, derivedName: name)
        }
        let newcomer = loop(id: uuid(1), bearingDegrees: 20)
        let name = try #require(materialized(occupants + [newcomer])[uuid(1)]?.derivedName)
        let digest = WorkoutRouteGroup.stableDigestHex(for: uuid(1))
        #expect(name == base + " (NNE·\(digest.prefix(3)))")
    }

    // MARK: - User-assigned names stay apart

    @Test func testRenameAndResetRoundTripsTheStoredName() throws {
        var group = try #require(materialized([loop(id: uuid(1), bearingDegrees: 0)])[uuid(1)])
        let stored = try #require(group.derivedName)

        group.name = "Canal Loop"
        #expect(displayNames([group])[group.id] == "Canal Loop")
        #expect(materialized([group])[group.id]?.derivedName == stored, "renaming is non-destructive")

        group.name = nil
        #expect(displayNames([group])[group.id] == stored, "clearing the rename returns the original")
    }

    @Test func testUserNamesAreNeverSuffixedButStillGetDistinctDerivedNames() throws {
        let result = materialized([
            loop(id: uuid(1), bearingDegrees: 0, name: "Home"),
            loop(id: uuid(2), bearingDegrees: 90, name: "Home"),
            loop(id: uuid(3), bearingDegrees: 180)
        ])
        let names = displayNames(Array(result.values))
        #expect(names[uuid(1)] == "Home")
        #expect(names[uuid(2)] == "Home")

        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
        #expect(result[uuid(3)]?.derivedName == base, "user-named groups do not unsettle an unnamed one")
        let derived = [uuid(1), uuid(2), uuid(3)].compactMap { result[$0]?.derivedName }
        #expect(Set(derived).count == 3, "got \(derived)")
    }

    // MARK: - Repair

    @Test func testDuplicatedStoredNameIsRepairedForTheLaterIDOnly() throws {
        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
        let result = materialized([
            loop(id: uuid(2), bearingDegrees: 90, derivedName: base),
            loop(id: uuid(1), bearingDegrees: 0, derivedName: base)
        ])
        #expect(result[uuid(1)]?.derivedName == base)
        #expect(result[uuid(2)]?.derivedName == base + " (E)")
    }

    @Test func testGroupWithoutSummaryStaysUnmaterialized() {
        let bare = WorkoutRouteGroup(id: uuid(1))
        #expect(materialized([bare])[uuid(1)]?.derivedName == nil)
    }

    // MARK: - Persistence

    @Test func testLegacyGroupWithoutDerivedNameDecodesAndRoundTrips() throws {
        let legacy = """
        {"id":"\(uuid(1).uuidString)","name":"Canal"}
        """
        let decoded = try JSONDecoder().decode(WorkoutRouteGroup.self, from: Data(legacy.utf8))
        #expect(decoded.name == "Canal")
        #expect(decoded.derivedName == nil)

        var named = decoded
        named.derivedName = "1.2 km Loop (NE)"
        let roundTripped = try JSONDecoder().decode(
            WorkoutRouteGroup.self,
            from: JSONEncoder().encode(named)
        )
        #expect(roundTripped == named)
    }

    @Test func testManifestRepairMaterializesDerivedName() {
        let workoutID = uuid(9)
        var group = loop(id: uuid(1), bearingDegrees: 0)
        group.representativeSummary?.workoutID = workoutID
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [workoutID],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: group.id)
            ]
        )
        manifest.normalizeForPersistence()
        #expect(
            manifest.routeGroups.first?.derivedName == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 1_200, closesLoop: true)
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
    /// more members wins, even though the other has the smaller id — the
    /// order that used to decide.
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
