import GameplayKit
import Foundation
import Testing
@testable import RunPlayCore

/// Two-stage route-grouping matching tests over synthetic routes.
///
/// Containment semantics — deliberately reversed from the original plan's
/// superset rule: a run that covers a route plus extra distance (spur,
/// warm-up, or longer finish) does NOT group with the route. Mutual
/// coverage — matched distance ÷ total distance on BOTH routes, from the
/// single existing solve — is the guard; the manual merge action is the
/// recovery path for genuine containment pairs. The measured grid behind
/// the product (budget, threshold) pair is in `RouteGroupingMeasurementTests`.
@Suite struct RouteGroupingTests {
    private let matcher = RouteGroupingMatcher()

    private func match(
        _ workout: RunWorkout,
        against representative: RunWorkout,
        policy: RouteGroupingPolicy = .default
    ) throws -> RouteGroupingMatchOutcome {
        try matcher.match(
            workout: workout,
            workoutFacts: RouteGroupingRouteFacts(workout: workout),
            representative: representative,
            representativeFacts: RouteGroupingRouteFacts(workout: representative),
            policy: policy,
            isCancelled: { false }
        )
    }

    // MARK: - Same route, different noise

    @Test func testIdenticalLoopWithGPSNoiseGroups() throws {
        let base = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0, noiseMeters: 0)
        let noisy = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 1, noiseMeters: 12)

        let outcome = try match(noisy, against: base)

        #expect(outcome.matches, "reason: \(String(describing: outcome.noMatchReason)), mutual \(outcome.mutualCoverage), median \(outcome.medianSeparationMeters), p90 \(outcome.p90SeparationMeters)")
        #expect(!outcome.isReversed)
        #expect(outcome.mutualCoverage >= RouteGroupingPolicy.default.minimumMutualCoverageFraction)
        #expect(outcome.medianSeparationMeters <= 35)
        #expect(outcome.p90SeparationMeters <= 100)
    }

    /// The short-route interaction: at the product budget a ~2 km identical
    /// pair must still clear the threshold — a budget/threshold mismatch
    /// here would reject identical short routes outright.
    @Test func testIdenticalShortLoopWithGPSNoiseGroups() throws {
        let clean = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 500),
            date: RouteGroupingFixtures.epoch
        )
        let noisy = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.seededNoise(
                on: RouteGroupingFixtures.squareLoop(
                    sideMeters: 500,
                    date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
                ),
                noiseMeters: 12,
                seed: 4_242
            ),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let outcome = try match(noisy, against: clean)

        #expect(outcome.matches, "reason: \(String(describing: outcome.noMatchReason)), mutual \(outcome.mutualCoverage) — the budget/coverage interaction must keep short identical routes above the threshold")
        #expect(outcome.mutualCoverage >= RouteGroupingPolicy.default.minimumMutualCoverageFraction)
    }

    // MARK: - Reversed direction

    @Test func testSameLoopReversedGroupsWithReversedFlag() throws {
        let forward = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0, noiseMeters: 0)
        let reversedPoints = RouteGroupingFixtures.reversed(
            forward.routePoints,
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )
        let reversed = RouteGroupingFixtures.workout(points: reversedPoints, date: reversedPoints[0].timestamp)

        let outcome = try match(reversed, against: forward)

        #expect(outcome.matches, "reason: \(String(describing: outcome.noMatchReason)), mutual \(outcome.mutualCoverage), median \(outcome.medianSeparationMeters)")
        #expect(outcome.isReversed, "the reversed traversal must be marked")
    }

    @Test func testOppositeDirectionExcludedWhenPolicyDisablesIt() throws {
        let forward = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0, noiseMeters: 0)
        let reversedPoints = RouteGroupingFixtures.reversed(
            forward.routePoints,
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )
        let reversed = RouteGroupingFixtures.workout(points: reversedPoints, date: reversedPoints[0].timestamp)
        let policy = RouteGroupingPolicy(matchesOppositeDirection: false)

        let outcome = try match(reversed, against: forward, policy: policy)

        #expect(!outcome.matches)
        #expect(outcome.noMatchReason == .oppositeDirectionExcluded)
    }

    @Test func testMemberReversalMarkerUsesCoarseDirectionProbe() {
        let forward = RouteGroupingFixtures.loopRepeat(sideMeters: 1_250, index: 0, noiseMeters: 0)
        let reversedPoints = RouteGroupingFixtures.reversed(
            forward.routePoints,
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )
        let reversed = RouteGroupingFixtures.workout(points: reversedPoints, date: reversedPoints[0].timestamp)

        // A closed loop's start and finish coincide, so endpoint proximity
        // cannot detect direction — the coarse ordered-sequence probe must.
        #expect(RouteGroupingMatcher.memberRunsOppositeDirection(member: reversed, representative: forward))
        #expect(!RouteGroupingMatcher.memberRunsOppositeDirection(member: forward, representative: forward))
    }

    // MARK: - Containment (superset rule deliberately reversed)

    @Test func testLoopPlusSpurDoesNotGroupWithLoop() throws {
        // 5 km loop + 800 m spur = 5.8 km, ratio 1.16 — inside [0.8, 1.25],
        // so stage 1 admits the pair and mutual coverage must reject it:
        // the superset side covers at most 5.0/5.8 ≈ 0.86 of itself. The
        // original plan grouped this pair; the reversal is deliberate (see
        // this file's header and the containment section of
        // docs/architecture.md).
        let loopDate = RouteGroupingFixtures.epoch
        let spurDate = loopDate.addingTimeInterval(86_400)
        let loop = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: loopDate
        )
        let superset = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.loopWithSpur(sideMeters: 1_250, spurMeters: 800, date: spurDate),
            date: spurDate
        )

        let outcome = try match(superset, against: loop)

        #expect(!outcome.matches, "mutual \(outcome.mutualCoverage) — containment must not group; manual merge is the recovery path")
        #expect(outcome.mutualCoverage < RouteGroupingPolicy.default.minimumMutualCoverageFraction)
    }

    @Test func testLoopMatchedAgainstItsOwnSupersetDoesNotGroup() throws {
        // Direction of matching follows the incremental pass: the new run
        // is matched against the existing group's representative, which may
        // be the longer superset. Containment is symmetric — the shorter
        // side is fully covered but the superset side is not.
        let loopDate = RouteGroupingFixtures.epoch
        let spurDate = loopDate.addingTimeInterval(86_400)
        let loop = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: loopDate
        )
        let superset = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.loopWithSpur(sideMeters: 1_250, spurMeters: 800, date: spurDate),
            date: spurDate
        )

        let outcome = try match(loop, against: superset)

        #expect(!outcome.matches, "mutual \(outcome.mutualCoverage) — containment must not group from either side")
        #expect(outcome.mutualCoverage < RouteGroupingPolicy.default.minimumMutualCoverageFraction)
    }

    @Test func testFiveKilometrePrefixOfSixKilometreRouteDoesNotGroup() throws {
        // Ratio 0.833 sits inside the stage-1 bounds, so this pair reaches
        // the solve and mutual coverage must be the guard: the 5 km side is
        // fully covered but the 6 km side covers at most 5/6.
        let long = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.straightLine(distanceMeters: 6_000),
            date: RouteGroupingFixtures.epoch
        )
        let prefix = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.straightLine(distanceMeters: 5_000),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let outcome = try match(prefix, against: long)

        #expect(!outcome.matches, "mutual \(outcome.mutualCoverage) — a prefix is not the same route")
        #expect(outcome.mutualCoverage < RouteGroupingPolicy.default.minimumMutualCoverageFraction)
    }

    // MARK: - Boundary around the mutual-coverage threshold

    @Test func testSharedPrefixSlightlyAboveThresholdGroups() throws {
        // Shared 4.9 km of a 5 km route → mutual coverage ≈ 0.97 (engine
        // fraction cap keeps ~2% unmatched), above the 0.90 threshold with
        // margin. Same length, same start: stage 1 admits easily.
        let dateA = RouteGroupingFixtures.epoch
        let dateB = dateA.addingTimeInterval(86_400)
        let east = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.divergingRoute(sharedMeters: 4_900, totalMeters: 5_000, tailEast: true, date: dateA),
            date: dateA
        )
        let west = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.divergingRoute(sharedMeters: 4_900, totalMeters: 5_000, tailEast: false, date: dateB),
            date: dateB
        )

        let outcome = try match(west, against: east)

        #expect(outcome.matches, "mutual \(outcome.mutualCoverage) — a ~0.97-coverage near-repeat must group above the 0.90 threshold")
    }

    @Test func testSharedPrefixWellBelowThresholdDoesNotGroup() throws {
        // Shared 3.75 km of a 5 km route → mutual coverage ≈ 0.72 (with the
        // fraction cap), below the 0.90 threshold: the diverging 1.25 km
        // tails are real different routes even though both start
        // identically. Sits between the loop+spur ceiling (0.862) and the
        // accept class floor, guarding the line from below.
        let dateA = RouteGroupingFixtures.epoch
        let dateB = dateA.addingTimeInterval(86_400)
        let east = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.divergingRoute(sharedMeters: 3_750, totalMeters: 5_000, tailEast: true, date: dateA),
            date: dateA
        )
        let west = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.divergingRoute(sharedMeters: 3_750, totalMeters: 5_000, tailEast: false, date: dateB),
            date: dateB
        )

        let outcome = try match(west, against: east)

        #expect(!outcome.matches, "mutual \(outcome.mutualCoverage) — a ~0.72-coverage pair must not group below the 0.90 threshold")
    }

    // MARK: - Partial overlap

    @Test func testLoopsSharingOneEdgeDoNotGroup() throws {
        // Two rectangle loops sharing the full bottom edge (~36% of each
        // perimeter): same start corner, same distance, overlapping bbox —
        // stage 1 admits the pair and the coverage threshold must reject it.
        let dateA = RouteGroupingFixtures.epoch
        let dateB = dateA.addingTimeInterval(86_400)
        let north = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.rectangleLoop(widthMeters: 1_000, heightMeters: 400, date: dateA),
            date: dateA
        )
        let south = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.rectangleLoop(widthMeters: 1_000, heightMeters: 400, mirrored: true, date: dateB),
            date: dateB
        )

        let outcome = try match(south, against: north)

        // The rejection may come from coverage or separation — the DTW can
        // warp the unshared sides together, but the separation statistics
        // expose it. Either axis must fail.
        #expect(!outcome.matches, "mutual \(outcome.mutualCoverage), median \(outcome.medianSeparationMeters), p90 \(outcome.p90SeparationMeters)")
        #expect(
            !(outcome.mutualCoverage >= RouteGroupingPolicy.default.minimumMutualCoverageFraction
                && outcome.medianSeparationMeters <= 35
                && outcome.p90SeparationMeters <= 100)
        )
    }

    @Test func testRoutesFarApartDoNotGroup() throws {
        let dateA = RouteGroupingFixtures.epoch
        let dateB = dateA.addingTimeInterval(86_400)
        let near = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: dateA),
            date: dateA
        )
        // Same shape offset ~30 km east: bbox overlap fails stage 1.
        let farPoints = RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: dateB).map { point in
            RoutePoint(
                timestamp: point.timestamp,
                latitude: point.latitude,
                longitude: point.longitude + 30_000 / RouteGroupingFixtures.metersPerDegreeLongitude,
                distanceFromStartMeters: point.distanceFromStartMeters,
                elapsedSeconds: point.elapsedSeconds,
                paceSecondsPerKilometer: point.paceSecondsPerKilometer,
                routeSegmentIndex: point.routeSegmentIndex
            )
        }
        let far = RouteGroupingFixtures.workout(points: farPoints, date: dateB)

        let outcome = try match(far, against: near)

        #expect(!outcome.matches)
        #expect(outcome.noMatchReason == .filteredOut)
    }

    // MARK: - Participation minimums

    @Test func testBelowMinimumDistanceYieldsNoParticipation() {
        let date = RouteGroupingFixtures.epoch
        let tiny = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 80),
            date: date
        )
        let facts = RouteGroupingRouteFacts(workout: tiny)
        #expect(!facts.canParticipate(policy: .default))
    }

    // MARK: - Facts

    @Test func testFactsCaptureBoundsEndpointsAndDistance() {
        let date = RouteGroupingFixtures.epoch
        let workout = RouteGroupingFixtures.workout(
            points: RouteGroupingFixtures.squareLoop(sideMeters: 1_000),
            date: date
        )
        let facts = RouteGroupingRouteFacts(workout: workout)

        #expect(abs(facts.totalDistanceMeters - 4_000) <= 1)
        #expect(facts.routePointCount == 201)
        #expect(abs(facts.startLatitude - RouteGroupingFixtures.baseLatitude) <= 1e-9)
        #expect(abs(facts.startLongitude - RouteGroupingFixtures.baseLongitude) <= 1e-9)
        #expect(abs(facts.finishLatitude - RouteGroupingFixtures.baseLatitude) <= 1e-9)
        #expect(abs(facts.finishLongitude - RouteGroupingFixtures.baseLongitude) <= 1e-9)
        #expect(facts.maxLatitude > facts.minLatitude)
        #expect(facts.maxLongitude > facts.minLongitude)
    }

    // MARK: - Reversal sample mirroring

    @Test func testReversedSamplesMirrorDistancesProgressAndHeadings() {
        let samples = [
            RouteAlignmentSample(
                xMeters: 0, zMeters: 0,
                distanceFromStartMeters: 0,
                routeSegmentIndex: 0,
                elapsedSeconds: 0,
                headingRadians: 0,
                normalizedProgress: 0
            ),
            RouteAlignmentSample(
                xMeters: 100, zMeters: 0,
                distanceFromStartMeters: 100,
                routeSegmentIndex: 0,
                elapsedSeconds: 30,
                headingRadians: .pi / 2,
                normalizedProgress: 0.5
            ),
            RouteAlignmentSample(
                xMeters: 200, zMeters: 0,
                distanceFromStartMeters: 200,
                routeSegmentIndex: 0,
                elapsedSeconds: 60,
                headingRadians: .pi,
                normalizedProgress: 1
            )
        ]

        let reversed = RouteGroupingMatcher.reversedSamples(samples, totalDistanceMeters: 200)

        // The reversed traversal starts at the old finish, so distances and
        // progress restart from zero and ascend.
        #expect(reversed.count == 3)
        #expect(abs(reversed[0].distanceFromStartMeters - 0) <= 1e-9)
        #expect(abs(reversed[2].distanceFromStartMeters - 200) <= 1e-9)
        #expect(reversed[0].distanceFromStartMeters < reversed[1].distanceFromStartMeters)
        #expect(reversed[1].distanceFromStartMeters < reversed[2].distanceFromStartMeters)
        #expect(abs(reversed[0].normalizedProgress - 0) <= 1e-9)
        #expect(abs(reversed[2].normalizedProgress - 1) <= 1e-9)
        #expect(abs((reversed[0].elapsedSeconds ?? -1) - 0) <= 1e-9)
        #expect(abs((reversed[2].elapsedSeconds ?? -1) - 60) <= 1e-9)
        // Headings flip by pi (wrapped) so the reversed traversal's headings
        // stay geometrically truthful.
        #expect(abs(reversed[1].headingRadians! - (-.pi / 2)) <= 1e-9)
        #expect(abs(reversed[2].headingRadians! - .pi) <= 1e-9)
    }

    // MARK: - Policy

    @Test func testDefaultPolicyThresholdsAndDirectionFlag() {
        let policy = RouteGroupingPolicy.default
        #expect(policy.minimumMutualCoverageFraction == 0.9)
        #expect(policy.maximumMedianSeparationMeters == 35)
        #expect(policy.maximumP90SeparationMeters == 100)
        #expect(policy.matchesOppositeDirection)
        #expect(policy.unmatchedBudgetMeters == 100)
        // The grouping DTW variant tightens the unmatched budget to the
        // measured grouping parameter (comparison keeps 500 m) and lifts
        // only the warp-run cap; the band-cell ceiling stays.
        #expect(policy.alignment.maximumUnmatchedPrefixSuffixMeters == 100)
        #expect(policy.alignment.maximumUnmatchedPrefixSuffixMeters != RouteAlignmentPolicy.default.maximumUnmatchedPrefixSuffixMeters)
        #expect(policy.alignment.maximumConsecutiveWarpSteps > RouteAlignmentPolicy.default.maximumConsecutiveWarpSteps)
        #expect(policy.alignment.maximumBandCells == RouteAlignmentPolicy.default.maximumBandCells)
    }

    // MARK: - Derived default name

    @Test func testDefaultDisplayNameDescribesGeometry() {
        let loop = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_234, closesLoop: true)
        #expect(loop.hasSuffix("Loop"))
        #expect(loop.hasPrefix("5.2 km"))

        let route = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 10_050, closesLoop: false)
        #expect(route.hasSuffix("Route"))
        #expect(route.hasPrefix("10.1 km") || route.hasPrefix("10,1 km"))
    }

    // MARK: - Collision-aware derived names

    private func derivedNames(
        _ groups: [WorkoutRouteGroup]
    ) -> [UUID: String] {
        WorkoutRouteGroup.derivedDisplayNames(
            for: groups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
    }

    private func derivedName(
        of group: WorkoutRouteGroup,
        in names: [UUID: String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String {
        try #require(names[group.id], sourceLocation: sourceLocation)
    }

    /// `%.1f km` rounding widens collisions: 1.16 km and 1.24 km both render
    /// "1.2 km". Two such loops sharing start AND finish points must still
    /// be distinguishable — the token is the start-to-extent-centre bearing,
    /// never the start-to-finish bearing, which for a loop is atan2(0, 0)
    /// noise.
    @Test func testSameRoundedDistanceLoopsWithSharedEndpointsGetDistinctTokens() throws {
        let north = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.rectangleLoop(widthMeters: 200, heightMeters: 1_200, date: RouteGroupingFixtures.epoch),
            date: RouteGroupingFixtures.epoch
        )
        let east = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.rectangleLoop(widthMeters: 1_200, heightMeters: 200, mirrored: true, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )
        // The loop-degeneracy premise, asserted so the fixture cannot drift
        // into something a start-to-finish bearing would accidentally
        // distinguish.
        for group in [north, east] {
            let facts = try #require(group.representativeSummary).facts
            #expect(abs(facts.startLatitude - facts.finishLatitude) <= 1e-12)
            #expect(abs(facts.startLongitude - facts.finishLongitude) <= 1e-12)
        }

        let names = derivedNames([north, east])

        let northName = try derivedName(of: north, in: names)
        let eastName = try derivedName(of: east, in: names)
        #expect(northName.hasSuffix("Loop (N)"), "got \(northName)")
        #expect(eastName.hasSuffix("Loop (E)"), "got \(eastName)")
        #expect(northName != eastName)
    }

    @Test func testPointToPointCollisionsUseDirectionTokens() throws {
        let north = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.straightLine(distanceMeters: 6_000),
            date: RouteGroupingFixtures.epoch
        )
        let east = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.eastLine(distanceMeters: 6_000, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let names = derivedNames([north, east])

        let northName = try derivedName(of: north, in: names)
        let eastName = try derivedName(of: east, in: names)
        #expect(northName.hasSuffix("Route (N)"), "got \(northName)")
        #expect(eastName.hasSuffix("Route (E)"), "got \(eastName)")
        #expect(northName != eastName)
    }

    /// A group whose base name nobody else holds is emitted unchanged —
    /// byte-identical to `defaultDisplayName`, composed not replaced.
    @Test func testUncollidedNamesAreUnchanged() throws {
        let loop = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: RouteGroupingFixtures.epoch
        )
        let route = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.straightLine(distanceMeters: 10_000, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let names = derivedNames([loop, route])

        #expect(
            try derivedName(of: loop, in: names) == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        )
        #expect(
            try derivedName(of: route, in: names) == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 10_000, closesLoop: false)
        )
        for name in names.values {
            #expect(!name.contains("("), "uncollided names must carry no suffix: \(name)")
        }
    }

    @Test func testUserNamesAreVerbatimAndNeverParticipate() throws {
        let renamed = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: RouteGroupingFixtures.epoch,
            name: "Morning Run"
        )
        // A user name that equals another group's derived base must not
        // push that group into disambiguation: user names never participate.
        let shadowing = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400),
            name: WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        )
        let derived = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: RouteGroupingFixtures.epoch.addingTimeInterval(172_800)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(172_800)
        )

        let names = derivedNames([renamed, shadowing, derived])

        #expect(try derivedName(of: renamed, in: names) == "Morning Run")
        #expect(
            try derivedName(of: shadowing, in: names) == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        )
        #expect(
            try derivedName(of: derived, in: names) == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        )
    }

    /// Two identically user-named groups stay identical — the user's choice,
    /// not a collision the rule repairs.
    @Test func testIdenticallyUserNamedGroupsStayIdentical() throws {
        let first = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: RouteGroupingFixtures.epoch,
            name: "Home"
        )
        let second = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.straightLine(distanceMeters: 6_000, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400),
            name: "Home"
        )

        let names = derivedNames([first, second])

        #expect(try derivedName(of: first, in: names) == "Home")
        #expect(try derivedName(of: second, in: names) == "Home")
    }

    /// The final tier: same base name AND same compass sector still never
    /// collides — every member gains a stable digest of its own group id
    /// ("NE·7f3"), the persisted identity. No rank or sort order
    /// participates, so nothing here depends on the dates.
    @Test func testTokenCollisionFallsBackToStableIdentityDigest() throws {
        let day = RouteGroupingFixtures.epoch
        let first = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 290, date: day),
            date: day,
            id: try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        )
        let second = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 300, date: day.addingTimeInterval(86_400)),
            date: day.addingTimeInterval(86_400),
            id: try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        )
        let third = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 310, date: day.addingTimeInterval(172_800)),
            date: day.addingTimeInterval(172_800),
            id: try #require(UUID(uuidString: "33333333-3333-3333-3333-333333333333"))
        )

        let names = derivedNames([first, second, third])

        #expect(Set(names.values).count == 3, "names: \(names)")
        for name in names.values {
            #expect(
                name.range(of: #"Loop \(NE·[0-9a-f]{3,}\)$"#, options: .regularExpression) != nil,
                "expected an identity-digest suffix, got \(name)"
            )
        }
    }

    /// The regression the rank-based scheme could not pass: a bulk archive
    /// import injects historically earlier workouts, so inserting a
    /// colliding group with an *earlier* start date must not rename any
    /// group already named — every discriminator is intrinsic, none is a
    /// position in a sorted list.
    @Test func testAddingCollidingGroupDoesNotRenameExistingGroups() throws {
        let day = RouteGroupingFixtures.epoch
        let existing = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 290, date: day),
            date: day,
            id: try #require(UUID(uuidString: "44444444-4444-4444-4444-444444444444"))
        )
        let neighbour = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 310, date: day.addingTimeInterval(86_400)),
            date: day.addingTimeInterval(86_400),
            id: try #require(UUID(uuidString: "55555555-5555-5555-5555-555555555555"))
        )

        let before = derivedNames([existing, neighbour])
        #expect(before[existing.id] != before[neighbour.id])

        // Same base name, same compass sector, start date earlier than
        // both — under a rank-based scheme this shifts every ordinal.
        let historical = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 280, date: day.addingTimeInterval(-2_592_000)),
            date: day.addingTimeInterval(-2_592_000),
            id: try #require(UUID(uuidString: "66666666-6666-6666-6666-666666666666"))
        )
        let after = derivedNames([existing, neighbour, historical])

        #expect(after[existing.id] == before[existing.id], "an earlier-dated colliding group must not rename an existing one")
        #expect(after[neighbour.id] == before[neighbour.id], "an earlier-dated colliding group must not rename an existing one")
        #expect(Set(after.values).count == 3, "names: \(after)")
    }

    /// The one rename a set-level rule cannot avoid: the first collision
    /// refines a bare name to a tokened one. Unrelated groups stay put.
    @Test func testAddingFirstCollisionRefinesBareNameToToken() throws {
        let day = RouteGroupingFixtures.epoch
        let loop = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: day),
            date: day
        )
        let unrelated = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.straightLine(distanceMeters: 10_000, date: day.addingTimeInterval(86_400)),
            date: day.addingTimeInterval(86_400)
        )

        let alone = derivedNames([loop, unrelated])

        let colliding = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.rectangleLoop(widthMeters: 2_400, heightMeters: 100, mirrored: true, date: day.addingTimeInterval(172_800)),
            date: day.addingTimeInterval(172_800)
        )
        let grown = derivedNames([loop, unrelated, colliding])

        #expect(grown[loop.id] != alone[loop.id], "the first collision must refine the bare name")
        #expect(grown[loop.id]?.hasSuffix("Loop (NE)") == true, "got \(String(describing: grown[loop.id]))")
        #expect(grown[colliding.id]?.hasSuffix("Loop (E)") == true, "got \(String(describing: grown[colliding.id]))")
        #expect(grown[unrelated.id] == alone[unrelated.id], "a non-colliding group must not move")
    }

    /// Two routes sharing a coarse NE sector split at the sixteen-point
    /// tier — still pure geometry, still learnable.
    @Test func testSameCoarseSectorRefinesToFineSectors() throws {
        let northNortheast = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.rectangleLoop(widthMeters: 184, heightMeters: 396, date: RouteGroupingFixtures.epoch),
            date: RouteGroupingFixtures.epoch
        )
        let eastNortheast = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.rectangleLoop(widthMeters: 396, heightMeters: 184, date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)),
            date: RouteGroupingFixtures.epoch.addingTimeInterval(86_400)
        )

        let names = derivedNames([northNortheast, eastNortheast])

        let fineName = try derivedName(of: northNortheast, in: names)
        let otherFineName = try derivedName(of: eastNortheast, in: names)
        #expect(fineName.hasSuffix("Loop (NNE)"), "got \(fineName)")
        #expect(otherFineName.hasSuffix("Loop (ENE)"), "got \(otherFineName)")
        #expect(fineName != otherFineName)
    }

    /// Per-member digest lengths: two ids found (seeded search over the
    /// real digest) to share a 3-hex prefix but differ at 6 lengthen to
    /// the 6-hex form, while a third member of the same cluster whose
    /// 3-hex prefix is already unique keeps it — only the groups that
    /// actually collide pay for a longer discriminator.
    @Test func testDigestTierExtendsOnlyForCollidingMembers() throws {
        var generator = GKMersenneTwisterRandomSource(seed: 9_913)
        var byPrefix: [String: UUID] = [:]
        var pair: (UUID, UUID)?
        var outsider: UUID?
        for _ in 0..<200_000 {
            let id = RouteGroupingFixtures.uuid(from: &generator)
            let digest = WorkoutRouteGroup.stableDigestHex(for: id)
            let short = String(digest.prefix(3))
            if pair == nil, let other = byPrefix[short],
               String(digest.prefix(6)) != String(WorkoutRouteGroup.stableDigestHex(for: other).prefix(6)) {
                pair = (other, id)
            } else if pair != nil, outsider == nil, !byPrefix.keys.contains(short) {
                outsider = id
            }
            byPrefix[short] = id
            if pair != nil, outsider != nil { break }
        }
        let (firstID, secondID) = try #require(pair, "seeded search must find a 3-hex digest collision")
        let thirdID = try #require(outsider, "seeded search must find a unique 3-hex digest")

        let day = RouteGroupingFixtures.epoch
        let first = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 290, date: day),
            date: day,
            id: firstID
        )
        let second = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 300, date: day.addingTimeInterval(86_400)),
            date: day.addingTimeInterval(86_400),
            id: secondID
        )
        let third = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 310, date: day.addingTimeInterval(172_800)),
            date: day.addingTimeInterval(172_800),
            id: thirdID
        )

        let names = derivedNames([first, second, third])

        let firstName = try derivedName(of: first, in: names)
        let secondName = try derivedName(of: second, in: names)
        let thirdName = try derivedName(of: third, in: names)
        #expect(firstName != secondName)
        #expect(firstName.range(of: #"Loop \(NE·[0-9a-f]{6}\)$"#, options: .regularExpression) != nil, "got \(firstName)")
        #expect(secondName.range(of: #"Loop \(NE·[0-9a-f]{6}\)$"#, options: .regularExpression) != nil, "got \(secondName)")
        #expect(
            thirdName.range(of: #"Loop \(NE·[0-9a-f]{3}\)$"#, options: .regularExpression) != nil,
            "a member whose 3-hex prefix is unique must keep it, got \(thirdName)"
        )
    }

    /// Issue #158. Eight of the sixteen fine sectors straddle a coarse
    /// boundary — NNE spans [11.25°, 33.75°) across the N/NE boundary at
    /// 22.5° — so the same fine token is reachable from two different
    /// coarse buckets. Each straddler is pushed to the fine tier by a
    /// coarse sibling of its own (0° forces 18°, 45° forces 27°), and both
    /// then render "(NNE)": escalation that compares only within a coarse
    /// bucket never sees the two meet, and no digest is appended. Every
    /// straddling sector gets the same four-group shape, at bearings 4.5°
    /// either side of the boundary — inside the ≥4° margin the population
    /// keeps against the fixture/projection scale mismatch — so a
    /// regression in any of the eight fails by name.
    @Test func testFineSectorStraddlingCoarseBoundaryNeverSharesAName() throws {
        var generator = GKMersenneTwisterRandomSource(seed: 158)
        let day = RouteGroupingFixtures.epoch
        for boundaryIndex in 0..<8 {
            let boundary = 22.5 + 45 * Double(boundaryIndex)
            func member(atBearing bearing: Double) -> WorkoutRouteGroup {
                RouteGroupingFixtures.namingGroup(
                    id: RouteGroupingFixtures.uuid(from: &generator),
                    bearingDegrees: bearing.truncatingRemainder(dividingBy: 360),
                    totalDistanceMeters: 5_000,
                    date: day
                )
            }
            let belowBoundary = member(atBearing: boundary - 4.5)
            let aboveBoundary = member(atBearing: boundary + 4.5)
            let belowCoarseSibling = member(atBearing: boundary - 22.5)
            let aboveCoarseSibling = member(atBearing: boundary + 22.5)
            let set = [belowBoundary, aboveBoundary, belowCoarseSibling, aboveCoarseSibling]

            let names = derivedNames(set)

            #expect(
                Set(names.values).count == set.count,
                "boundary \(boundary)°: names must be pairwise distinct, got \(names.values.sorted())"
            )
            let below = try derivedName(of: belowBoundary, in: names)
            let above = try derivedName(of: aboveBoundary, in: names)
            #expect(below != above, "boundary \(boundary)°: both straddlers rendered \(below)")
            // The straddlers share their fine token, so the digest is the
            // only discriminator left to them; the coarse siblings settle
            // at their own fine token, which is also their coarse one.
            for name in [below, above] {
                #expect(
                    name.range(of: #"Loop \([A-Z]{3}·[0-9a-f]{3,}\)$"#, options: .regularExpression) != nil,
                    "boundary \(boundary)°: expected a fine token plus digest, got \(name)"
                )
            }
            for sibling in [belowCoarseSibling, aboveCoarseSibling] {
                let name = try derivedName(of: sibling, in: names)
                #expect(
                    name.range(of: #"Loop \([A-Z]{1,2}\)$"#, options: .regularExpression) != nil,
                    "boundary \(boundary)°: expected a bare compass token, got \(name)"
                )
            }
        }
    }

    /// The two straddlers alone are not a collision — their coarse tokens
    /// differ ("(N)" / "(NE)") — so the names must stay at the coarse tier
    /// until a coarse sibling of each arrives; the fix must not pre-empt
    /// the digest for a pair that never actually meets.
    @Test func testStraddlingPairWithoutCoarseSiblingsKeepsCoarseTokens() throws {
        let day = RouteGroupingFixtures.epoch
        let north = RouteGroupingFixtures.namingGroup(
            id: try #require(UUID(uuidString: "77777777-7777-7777-7777-777777777777")),
            bearingDegrees: 18,
            totalDistanceMeters: 5_000,
            date: day
        )
        let northEast = RouteGroupingFixtures.namingGroup(
            id: try #require(UUID(uuidString: "88888888-8888-8888-8888-888888888888")),
            bearingDegrees: 27,
            totalDistanceMeters: 5_000,
            date: day
        )

        let names = derivedNames([north, northEast])

        #expect(try derivedName(of: north, in: names).hasSuffix("Loop (N)"), "got \(names)")
        #expect(try derivedName(of: northEast, in: names).hasSuffix("Loop (NE)"), "got \(names)")
    }

    /// The resolver compares rendered names, so a coarse label that equals
    /// another member's fine label is a collision too. The compass cannot
    /// produce this shape today — every same-labelled fine sector nests
    /// inside its coarse sector, so two members sharing a principal-wind
    /// fine token already shared its coarse token — which is why this
    /// test feeds `resolveCollisions` a synthetic token table rather than
    /// bearings: it pins the resolver's contract, not a reachable
    /// geometry. Here `settled` would rest at coarse "(NE)" while
    /// `escalated`, pushed to the fine tier by `sibling`, would also
    /// render "(NE)"; both must climb to the digest instead.
    @Test func testCoarseLabelEqualToAnotherMembersFineLabelStillEscalates() throws {
        let settled = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")),
            baseName: "1.2 km Loop",
            coarseToken: "NE",
            fineToken: "NE"
        )
        let escalated = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")),
            baseName: "1.2 km Loop",
            coarseToken: "Q",
            fineToken: "NE"
        )
        let sibling = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "cccccccc-cccc-cccc-cccc-cccccccccccc")),
            baseName: "1.2 km Loop",
            coarseToken: "Q",
            fineToken: "Z"
        )

        var details: [UUID: RouteGroupDerivedName] = [:]
        WorkoutRouteGroup.resolveCollisions(among: [settled, escalated, sibling], into: &details)

        #expect(details.count == 3)
        #expect(Set(details.values.map(\.name)).count == 3, "names: \(details.values.map(\.name).sorted())")
        for candidate in [settled, escalated] {
            let entry = try #require(details[candidate.groupID])
            #expect(entry.tier == .digest, "\(entry.name)")
            #expect(entry.name.hasPrefix("1.2 km Loop (NE·"), "got \(entry.name)")
        }
        #expect(try #require(details[sibling.groupID]).name == "1.2 km Loop (Z)")
    }

    /// The escalation is a fixpoint, not three fixed passes. A member that
    /// climbs can land on the name of a member that had already settled a
    /// tier below, which must then climb in a later round. Here `climber`
    /// and `partner` share coarse "P" and split at the fine tier, where
    /// `climber` renders "(Q)" — the coarse token `settled` had already
    /// stopped on. A resolver that ran one pass per tier would leave those
    /// two sharing "1.2 km Loop (Q)"; the fixpoint drives `climber` on to
    /// the digest and `settled` to its own fine token. Synthetic tokens,
    /// because the real tables cannot produce this (a same-labelled fine
    /// sector nests inside its coarse sector) — the contract belongs to the
    /// resolver, not to the compass.
    @Test func testAClimbCreatingANewCollisionEscalatesTheSettledMemberToo() throws {
        let climber = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "dddddddd-dddd-dddd-dddd-dddddddddddd")),
            baseName: "1.2 km Loop",
            coarseToken: "P",
            fineToken: "Q"
        )
        let partner = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee")),
            baseName: "1.2 km Loop",
            coarseToken: "P",
            fineToken: "R"
        )
        let settled = RouteGroupDerivedNameCandidate(
            groupID: try #require(UUID(uuidString: "ffffffff-ffff-ffff-ffff-ffffffffffff")),
            baseName: "1.2 km Loop",
            coarseToken: "Q",
            fineToken: "Z"
        )

        var details: [UUID: RouteGroupDerivedName] = [:]
        WorkoutRouteGroup.resolveCollisions(among: [climber, partner, settled], into: &details)

        #expect(details.count == 3)
        #expect(
            Set(details.values.map(\.name)).count == 3,
            "names: \(details.values.map(\.name).sorted())"
        )
        let climberEntry = try #require(details[climber.groupID])
        #expect(climberEntry.tier == .digest, "got \(climberEntry.name)")
        #expect(climberEntry.name.hasPrefix("1.2 km Loop (Q·"), "got \(climberEntry.name)")
        #expect(try #require(details[partner.groupID]).name == "1.2 km Loop (R)")
        #expect(
            try #require(details[settled.groupID]).name == "1.2 km Loop (Z)",
            "the settled member must climb once the arrival takes its coarse name"
        )
    }

    /// The terminal guard. Two candidates carrying the same group id — a
    /// manifest whose duplicate groups were never repaired — reach the
    /// digest tier still rendering alike, and nothing below can separate
    /// them. Escalation collects only members *below* the digest tier, so
    /// the round produces no climbers and the loop ends, accepting the
    /// duplicate instead of spinning. Note the failure mode this pins is a
    /// hang, not an assertion: if the guard were dropped, this test would
    /// run until the suite times out.
    @Test func testDuplicateGroupIDsStopAtTheTerminalTier() throws {
        let shared = try #require(UUID(uuidString: "abababab-abab-abab-abab-abababababab"))
        let first = RouteGroupDerivedNameCandidate(
            groupID: shared,
            baseName: "1.2 km Loop",
            coarseToken: "NE",
            fineToken: "NE"
        )
        let second = RouteGroupDerivedNameCandidate(
            groupID: shared,
            baseName: "1.2 km Loop",
            coarseToken: "NE",
            fineToken: "NE"
        )

        var details: [UUID: RouteGroupDerivedName] = [:]
        WorkoutRouteGroup.resolveCollisions(among: [first, second], into: &details)

        // One id, one entry: the duplicate collapses onto itself.
        #expect(details.count == 1)
        let entry = try #require(details[shared])
        #expect(entry.tier == .fullID)
        #expect(entry.digestDiscriminator == shared.uuidString)
        #expect(entry.name == "1.2 km Loop (NE·\(shared.uuidString))")
    }

    // MARK: - Derived-name invariants over a generated population

    /// Seeded Fisher–Yates — the order-independence property must not draw
    /// from the system RNG.
    private func shuffledGroups(_ groups: [WorkoutRouteGroup], seed: UInt64) -> [WorkoutRouteGroup] {
        let generator = GKMersenneTwisterRandomSource(seed: seed)
        var array = groups
        for index in stride(from: array.count - 1, through: 1, by: -1) {
            array.swapAt(index, generator.nextInt(upperBound: index + 1))
        }
        return array
    }

    /// The scheme's whole value is its invariants, so they are asserted
    /// over generated populations at the scale issue #130 produced (286
    /// routes from 317 activities), not only over hand-picked examples.
    /// The seed is fixed — a failure is reproducible from the test name
    /// alone. One seed is one sample of the partition; the test itself
    /// asserts that this population reaches every tier and a 3-hex digest
    /// cluster.
    @Test func testDerivedNameInvariantsOverGeneratedPopulation() throws {
        let seed: UInt64 = 7
        let population = RouteGroupingFixtures.derivedNamePopulation(seed: seed, count: 300)
        let details = WorkoutRouteGroup.derivedNameDetails(
            for: population,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )

        // Every input group is keyed exactly once.
        #expect(details.count == population.count, "seed \(seed)")

        // Uniqueness over derived names; user-assigned names may
        // repeat — that is the user's choice.
        let derived = details.values.filter { !$0.isUserAssigned }
        #expect(
            Set(derived.map(\.name)).count == derived.count,
            "seed \(seed): derived names must be pairwise distinct"
        )

        // Every tier is reachable at this scale, and the full-UUID
        // corner is not: a 300-group population reaching it means the
        // digest ladder is mis-tuned — better to learn that from a
        // test than from a menu.
        let tiers = Set(derived.map(\.tier))
        for tier in [RouteGroupDerivedNameTier.bare, .coarseToken, .fineToken, .digest] {
            #expect(tiers.contains(tier), "seed \(seed): expected \(tier) coverage")
        }
        #expect(!tiers.contains(.fullID), "seed \(seed): the full-UUID corner must stay unreached")

        // No discriminator in one cluster is a proper prefix of
        // another — stronger than "mixed lengths compare safely as
        // whole strings": a group keeping L digits has, by
        // construction, no sibling sharing them, so no longer
        // discriminator can begin with its either. The ambiguity
        // that occasionally makes short git object names awkward
        // cannot arise here, and this pins the same-length
        // comparison the rule depends on.
        assertDigestDiscriminatorsArePrefixFree(derived, seed: seed)

        // Order independence: a seeded shuffle changes nothing.
        #expect(
            WorkoutRouteGroup.derivedNameDetails(
                for: shuffledGroups(population, seed: seed &+ 1),
                loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
            ) == details,
            "seed \(seed): input order must not change a single entry"
        )

        // Insertion refines, never re-labels. A non-colliding arrival
        // changes nothing at all; colliding arrivals (including the
        // historically earlier workouts a bulk archive import injects)
        // leave every pre-existing name unchanged or refined — and a
        // digest-tier group the newcomer does not collide with must
        // be untouched, byte for byte.
        let firstDigestCluster = derived
            .filter { $0.tier == .digest && $0.digestDiscriminator?.count == 3 }
            .sorted { $0.groupID.uuidString < $1.groupID.uuidString }
            .first
        let anchor = try #require(
            firstDigestCluster,
            "seed \(seed): expected a 3-hex digest cluster to aim a colliding newcomer at"
        )
        let anchorGroup = try #require(population.first { $0.id == anchor.groupID })
        let anchorDiscriminator = try #require(anchor.digestDiscriminator)
        var newcomerSearch = GKMersenneTwisterRandomSource(seed: seed &+ 55)

        func collidingID() throws -> UUID {
            for _ in 0..<1_000_000 {
                let id = RouteGroupingFixtures.uuid(from: &newcomerSearch)
                if String(WorkoutRouteGroup.stableDigestHex(for: id).prefix(3)) == anchorDiscriminator {
                    return id
                }
            }
            return try #require(nil as UUID?, "seed \(seed): digest-prefix search exhausted")
        }

        func newcomerInAnchorCluster(id: UUID, deltaSeconds: TimeInterval) -> WorkoutRouteGroup {
            // Facts copied verbatim from the anchor, so the newcomer
            // lands in exactly its base-name and fine-sector cluster.
            WorkoutRouteGroup(
                id: id,
                representativeSummary: WorkoutRouteGroupSummary(
                    workoutID: id,
                    startDate: anchorGroup.representativeSummary?.startDate?.addingTimeInterval(deltaSeconds),
                    facts: anchorGroup.representativeSummary?.facts
                        ?? RouteGroupingRouteFacts(
                            minLatitude: 0, maxLatitude: 0,
                            minLongitude: 0, maxLongitude: 0,
                            startLatitude: 0, startLongitude: 0,
                            finishLatitude: 0, finishLongitude: 0,
                            totalDistanceMeters: 0,
                            routePointCount: 0,
                            discardedCoordinatePointCount: 0
                        )
                )
            )
        }

        let newcomers: [(group: WorkoutRouteGroup, colliding: Bool)] = [
            (
                RouteGroupingFixtures.namingGroup(
                    id: RouteGroupingFixtures.uuid(from: &newcomerSearch),
                    bearingDegrees: 207,
                    totalDistanceMeters: 40_000,
                    closesLoop: false,
                    date: RouteGroupingFixtures.epoch.addingTimeInterval(50_000_000)
                ),
                false
            ),
            (newcomerInAnchorCluster(id: try collidingID(), deltaSeconds: 1_000), true),
            (newcomerInAnchorCluster(id: try collidingID(), deltaSeconds: -315_360_000), true)
        ]

        for newcomer in newcomers {
            try assertInsertionRefines(
                population: population, details: details, newcomer: newcomer, seed: seed
            )
        }
    }

    /// No discriminator in one digest cluster is a proper prefix of another.
    private func assertDigestDiscriminatorsArePrefixFree(
        _ derived: [RouteGroupDerivedName], seed: UInt64
    ) {
        var digestClusters: [String: [String]] = [:]
        for entry in derived where entry.tier == .digest {
            digestClusters["\(entry.baseName)|\(entry.fineToken ?? "")", default: []]
                .append(entry.digestDiscriminator ?? "")
        }
        for (cluster, discriminators) in digestClusters {
            for discriminator in discriminators {
                for other in discriminators where other != discriminator {
                    #expect(
                        !other.hasPrefix(discriminator),
                        "seed \(seed): '\(discriminator)' is a prefix of '\(other)' in \(cluster)"
                    )
                }
            }
        }
    }

    /// Adding one newcomer to the population leaves user names alone, changes
    /// nothing for a non-colliding arrival, and for a colliding one only
    /// raises tiers, keeps base names, and lengthens a colliding digest by
    /// prefix.
    private func assertInsertionRefines(
        population: [WorkoutRouteGroup],
        details: [UUID: RouteGroupDerivedName],
        newcomer: (group: WorkoutRouteGroup, colliding: Bool),
        seed: UInt64
    ) throws {
        let after = WorkoutRouteGroup.derivedNameDetails(
            for: population + [newcomer.group],
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
        let newcomerDigest = WorkoutRouteGroup.stableDigestHex(for: newcomer.group.id)
        for old in details.values {
            let new = try #require(after[old.groupID], "seed \(seed)")
            if old.isUserAssigned {
                #expect(new == old, "seed \(seed): user names never move")
                continue
            }
            if !newcomer.colliding {
                #expect(new == old, "seed \(seed): a non-colliding arrival must change nothing")
                continue
            }
            #expect(new.tier >= old.tier, "seed \(seed): a group's tier never decreases")
            #expect(new.baseName == old.baseName, "seed \(seed): a group's base name never changes")
            guard old.tier == .digest, new.tier == .digest,
                  let oldDiscriminator = old.digestDiscriminator else { continue }
            if newcomerDigest.hasPrefix(oldDiscriminator) {
                #expect(
                    new.digestDiscriminator?.hasPrefix(oldDiscriminator) == true,
                    "seed \(seed): a colliding digest may only lengthen by prefix, \(String(describing: old.digestDiscriminator)) → \(String(describing: new.digestDiscriminator))"
                )
            } else {
                #expect(
                    new == old,
                    "seed \(seed): an arrival cannot change a name it does not collide with"
                )
            }
        }
    }

    /// Ordinary GPS jitter on the representative must not flip the compass
    /// sector: the token is a property of the route's extent, and sectors
    /// are 45° wide.
    @Test func testTokenStableAcrossRepresentativeGPSNoise() throws {
        let day = RouteGroupingFixtures.epoch
        let clean = RouteGroupingFixtures.squareLoop(sideMeters: 1_250, date: day)
        let noisy = RouteGroupingFixtures.seededNoise(on: clean, noiseMeters: 12, seed: 4_242)
        // Same base name, different compass sector — the collision partner
        // that forces the token to appear at all.
        let partner = RouteGroupingFixtures.rectangleLoop(widthMeters: 2_400, heightMeters: 100, mirrored: true, date: day.addingTimeInterval(86_400))

        let cleanGroup = RouteGroupingFixtures.group(representative: clean, date: day)
        let noisyGroup = RouteGroupingFixtures.group(representative: noisy, date: day)
        let partnerGroup = RouteGroupingFixtures.group(
            representative: partner,
            date: day.addingTimeInterval(86_400)
        )

        let withClean = try derivedName(of: cleanGroup, in: derivedNames([cleanGroup, partnerGroup]))
        let withNoisy = try derivedName(of: noisyGroup, in: derivedNames([noisyGroup, partnerGroup]))

        #expect(withClean.hasSuffix("Loop (NE)"), "got \(withClean)")
        #expect(withNoisy == withClean)
    }

    @Test func testMissingRepresentativeSummaryFallsBackWithoutCrashing() throws {
        let plain = WorkoutRouteGroup()
        let healthy = RouteGroupingFixtures.group(
            representative: RouteGroupingFixtures.squareLoop(sideMeters: 1_250),
            date: RouteGroupingFixtures.epoch
        )

        let names = derivedNames([plain, healthy])

        #expect(try derivedName(of: plain, in: names) == "Route")
        #expect(
            try derivedName(of: healthy, in: names) == WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        )

        // Two summary-less groups still never collide: the identity-digest
        // tier applies to the plain fallback name too. Both carry a digest
        // — which one gets which is intrinsic to the id, so assert the
        // pair, not the assignment.
        let other = WorkoutRouteGroup()
        let pair = derivedNames([plain, other])
        let pairNames = Set(pair.values)
        #expect(pairNames.count == 2, "names: \(pair)")
        for name in pairNames {
            #expect(
                name.range(of: #"^Route \([0-9a-f]{3,}\)$"#, options: .regularExpression) != nil,
                "expected a digest-suffixed fallback, got \(name)"
            )
        }
    }
}
