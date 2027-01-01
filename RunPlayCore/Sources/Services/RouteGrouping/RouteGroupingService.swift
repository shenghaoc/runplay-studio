import Foundation

/// Pass orchestration for automatic route grouping.
///
/// The service is pure and store-free: callers supply loaded workouts (and,
/// for incremental passes, a loader for existing group representatives) and
/// receive library-level values. Persistence, revision discipline, and
/// progress UI belong to `WorkoutLibraryStoreActor` and the Studio view
/// model.
///
/// One greedy rule: a workout is matched against existing groups'
/// representatives only — never against every member — and joins the
/// best-scoring match. The representative is a pure function of the member
/// set (highest route quality, earliest canonical date tiebreak).
struct RouteGroupingService: Sendable {
    private let matcher: RouteGroupingMatcher

    public init(matcher: RouteGroupingMatcher = RouteGroupingMatcher()) {
        self.matcher = matcher
    }

    /// Result of one incremental assignment pass.
    struct AssignmentResult: Sendable, Equatable {
        /// Complete updated group list (existing groups with refreshed
        /// summaries plus any newly created groups).
        public var groups: [WorkoutRouteGroup]
        /// Assignment records for the new workouts only.
        public var assignments: [WorkoutRouteGroupAssignment]
        /// How many new workouts joined an existing group.
        var joinedCount: Int
        /// How many new workouts founded a new (initially singleton) group.
        var createdCount: Int

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment],
            joinedCount: Int,
            createdCount: Int
        ) {
            self.groups = groups
            self.assignments = assignments
            self.joinedCount = joinedCount
            self.createdCount = createdCount
        }
    }

    /// One in-memory group under construction during a pass.
    private struct WorkingGroup {
        var group: WorkoutRouteGroup
        /// Representative identity + facts. Always populated by the pass.
        var representativeSummary: WorkoutRouteGroupSummary
    }

    // MARK: - Incremental assignment

    /// Assigns newly imported workouts to existing route groups.
    ///
    /// New workouts are processed in canonical start-date order (UUID
    /// tiebreak) so a batch import behaves like the same imports arriving
    /// one by one; each can found a group for the next. The candidate groups
    /// of one workout are matched at the same time, and
    /// `representativeLoader` runs that way too. Each is matched only against groups whose persisted
    /// representative summary passes the stage-1 filter; the representative
    /// snapshot for a surviving candidate comes from `representativeLoader`,
    /// which may return `nil` (unreadable snapshot) and simply removes that
    /// group from consideration. A workout matching nothing founds a new
    /// singleton group, so every participating run is discoverable as a
    /// representative.
    public func assign(
        newWorkouts: [RunWorkout],
        existingGroups: [WorkoutRouteGroup],
        policy: RouteGroupingPolicy,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        representativeLoader: @escaping @Sendable (UUID) async throws -> RunWorkout?
    ) async throws -> AssignmentResult {
        let ordered = Self.chronologicallyOrdered(newWorkouts)
        var working: [WorkingGroup] = existingGroups.map { group in
            // A group whose representative summary is missing cannot be
            // matched; it still carries its members and survives the pass.
            let summary = group.representativeSummary
                ?? WorkoutRouteGroupSummary(
                    workoutID: UUID(),
                    startDate: nil,
                    facts: RouteGroupingRouteFacts(
                        minLatitude: 0, maxLatitude: 0,
                        minLongitude: 0, maxLongitude: 0,
                        startLatitude: 0, startLongitude: 0,
                        finishLatitude: 0, finishLongitude: 0,
                        totalDistanceMeters: 0,
                        routePointCount: 0,
                        discardedCoordinatePointCount: 0
                    )
                )
            return WorkingGroup(group: group, representativeSummary: summary)
        }

        var assignments: [WorkoutRouteGroupAssignment] = []
        assignments.reserveCapacity(ordered.count)
        var joined = 0
        var created = 0

        for workout in ordered {
            guard let route = try Self.participatingRoute(
                of: workout,
                policy: policy,
                isCancelled: isCancelled,
                assignments: &assignments
            ) else {
                continue
            }
            let facts = route.facts
            let date = route.date

            let best = try await bestMatch(
                for: workout, facts: facts, among: working, policy: policy,
                isCancelled: isCancelled, representativeLoader: representativeLoader
            )

            if let best {
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: working[best.index].group.id
                ))
                joined += 1
                // The representative only changes when the joiner outranks it.
                let joinerSummary = WorkoutRouteGroupSummary(
                    workoutID: workout.id,
                    startDate: date,
                    facts: facts
                )
                if joinerSummary.ranksAbove(working[best.index].representativeSummary) {
                    working[best.index].representativeSummary = joinerSummary
                }
            } else {
                let group = WorkoutRouteGroup()
                working.append(WorkingGroup(
                    group: group,
                    representativeSummary: WorkoutRouteGroupSummary(
                        workoutID: workout.id,
                        startDate: date,
                        facts: facts
                    )
                ))
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: group.id
                ))
                created += 1
            }
        }

        let groups = working.map { entry in
            var group = entry.group
            group.representativeSummary = entry.representativeSummary
            return group
        }

        return AssignmentResult(
            groups: groups,
            assignments: assignments,
            joinedCount: joined,
            createdCount: created
        )
    }

    // MARK: - Helpers

    /// The best-scoring group for one workout.
    ///
    /// Stage 1 over representative summaries, then stage 2 against loaded
    /// representative snapshots. Several candidates are matched at the same
    /// time. Their results are taken in group order, so the winner of a tie
    /// and the first error are those of a serial pass.
    private func bestMatch(
        for workout: RunWorkout,
        facts: RouteGroupingRouteFacts,
        among working: [WorkingGroup],
        policy: RouteGroupingPolicy,
        isCancelled: @escaping @Sendable () -> Bool,
        representativeLoader: @escaping @Sendable (UUID) async throws -> RunWorkout?
    ) async throws -> (index: Int, outcome: RouteGroupingMatchOutcome)? {
        let candidates = working.indices.filter {
            RouteGroupCandidateFilter.isCandidate(facts, working[$0].representativeSummary.facts, policy: policy)
        }
        let summaries = candidates.map { working[$0].representativeSummary }
        var best: (index: Int, outcome: RouteGroupingMatchOutcome)?
        var failure: (any Error)?
        await OrderedConcurrentWork.run(
            costs: summaries.map(\.facts.routePointCount),
            maxCost: WorkoutImportResourceLimits.maxRoutePointCount,
            operation: { [matcher] position -> Result<RouteGroupingMatchOutcome?, any Error> in
                do {
                    guard let representative = try await representativeLoader(summaries[position].workoutID) else {
                        return .success(nil)
                    }
                    return .success(try matcher.match(
                        workout: workout,
                        workoutFacts: facts,
                        representative: representative,
                        representativeFacts: summaries[position].facts,
                        policy: policy,
                        isCancelled: isCancelled
                    ))
                } catch {
                    return .failure(error)
                }
            },
            consume: { position, result in
                switch result {
                case .success(let outcome):
                    if let outcome, outcome.matches {
                        best = Self.betterMatch(best, or: (candidates[position], outcome))
                    }
                    return true
                case .failure(let error):
                    failure = error
                    return false
                }
            }
        )
        if let failure { throw failure }
        return best
    }

    /// The per-workout prelude. Checks cancellation
    /// and derives the workout's route facts and start
    /// date. A workout that cannot take part in grouping gets an ungrouped
    /// assignment and returns nil.
    private static func participatingRoute(
        of workout: RunWorkout,
        policy: RouteGroupingPolicy,
        isCancelled: @Sendable () -> Bool,
        assignments: inout [WorkoutRouteGroupAssignment]
    ) throws -> (facts: RouteGroupingRouteFacts, date: Date?)? {
        if isCancelled() {
            throw CancellationError()
        }
        let facts = RouteGroupingRouteFacts(workout: workout)
        let date = WorkoutLibraryEntry.canonicalStartDate(for: workout)

        guard facts.canParticipate(policy: policy) else {
            assignments.append(WorkoutRouteGroupAssignment(
                workoutID: workout.id,
                groupID: nil
            ))
            return nil
        }
        return (facts, date)
    }

    /// The best match so far after one more matching candidate. Only a
    /// strictly higher similarity score replaces the current best, so on a
    /// tie the earlier candidate in evaluation order wins.
    private static func betterMatch(
        _ best: (index: Int, outcome: RouteGroupingMatchOutcome)?,
        or candidate: (index: Int, outcome: RouteGroupingMatchOutcome)
    ) -> (index: Int, outcome: RouteGroupingMatchOutcome) {
        guard let best else { return candidate }
        return candidate.outcome.similarityScore > best.outcome.similarityScore ? candidate : best
    }

    private static func chronologicallyOrdered(_ workouts: [RunWorkout]) -> [RunWorkout] {
        workouts
            .filter { WorkoutLibraryEntry.canonicalStartDate(for: $0) != nil }
            .sorted { lhs, rhs in
                let lhsDate = WorkoutLibraryEntry.canonicalStartDate(for: lhs) ?? .distantPast
                let rhsDate = WorkoutLibraryEntry.canonicalStartDate(for: rhs) ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate < rhsDate
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }
}
