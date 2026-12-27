import Foundation
import Testing
@testable import RunPlayCore

/// Two-stage route-grouping matching tests over synthetic routes.
///
/// Containment semantics: a run that covers a route plus extra distance
/// (spur, warm-up, or longer finish) does NOT group with the route. Mutual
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

    // MARK: - Containment

    @Test func testLoopPlusSpurDoesNotGroupWithLoop() throws {
        // 5 km loop + 800 m spur = 5.8 km. The boxes overlap and the start
        // is shared, so stage 1 admits the pair and mutual coverage must
        // reject it: the superset side covers at most 5.0/5.8 ≈ 0.86 of
        // itself (see docs/rulings.md#route-grouping-thresholds).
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
        // The boxes overlap and the start is shared, so this pair reaches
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
        // Shared 4.9 km of a 5 km route → mutual coverage about 0.98 (the
        // 100 m budget leaves 2 % unmatched), above the 0.90 threshold with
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
        // Shared 3.75 km of a 5 km route. The solve pairs the two diverging
        // 1.25 km tails step by step, so mutual coverage stays about 0.98; the
        // 90th-percentile separation (about 1.3 km, limit 100 m) is what
        // rejects the pair.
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

    // MARK: - Derived default name

    @Test func testDefaultDisplayNameDescribesGeometry() {
        let loop = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_234, closesLoop: true)
        #expect(loop.hasSuffix("Loop"))
        #expect(loop.hasPrefix("5.2 km"))

        let route = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 10_050, closesLoop: false)
        #expect(route.hasSuffix("Route"))
        #expect(route.hasPrefix("10.1 km") || route.hasPrefix("10,1 km"))
    }
}
