import Foundation

/// Pass orchestration for automatic route grouping.
///
/// The service is pure and store-free: callers supply loaded workouts (and,
/// for incremental passes, a loader for existing group representatives) and
/// receive manifest-level values. Persistence, revision discipline, and
/// progress UI belong to `WorkoutLibraryStoreActor` and the Studio view
/// model.
///
/// One greedy rule governs both entry points so results stay consistent: a
/// workout is matched against existing groups' effective representatives
/// only — never against every member — and joins the best-scoring match.
/// Because the effective representative is a pure function of the member set
/// (highest route quality, earliest canonical date tiebreak, user pin
/// override), a chronologically imported library incremental-assigns into
/// exactly the groups a full re-cluster produces.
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

    /// Result of one full re-cluster pass.
    struct ReclusterResult: Sendable, Equatable {
        public var groups: [WorkoutRouteGroup]
        /// Assignment records for every library workout.
        public var assignments: [WorkoutRouteGroupAssignment]

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment]
        ) {
            self.groups = groups
            self.assignments = assignments
        }
    }

    /// One in-memory group under construction during a pass.
    private struct WorkingGroup {
        var group: WorkoutRouteGroup
        /// Effective representative identity + facts. Always populated by
        /// the pass; the derived-rule override (pin) is applied when the
        /// manifest value is materialized.
        var representativeSummary: WorkoutRouteGroupSummary
        /// The representative snapshot itself. Re-cluster holds the whole
        /// library in memory and keeps this current; incremental passes
        /// leave it `nil` and load on demand instead.
        var representativeWorkout: RunWorkout?
        /// Whether the user pinned this group's representative (pin survives
        /// re-cluster only when the pinned workout still lands here).
        var isPinned: Bool
    }

    // MARK: - Incremental assignment

    /// Assigns newly imported workouts to existing route groups.
    ///
    /// New workouts are processed in canonical start-date order (UUID
    /// tiebreak) so a batch import behaves like the same imports arriving
    /// one by one. Each is matched only against groups whose persisted
    /// representative summary passes the stage-1 filter; the representative
    /// snapshot for a surviving candidate comes from `representativeLoader`,
    /// which may return `nil` (unreadable snapshot) and simply removes that
    /// group from consideration. A workout matching nothing founds a new
    /// singleton group — every participating run is discoverable as a
    /// representative, which is what keeps incremental assignment and a full
    /// re-cluster equivalent.
    public func assign(
        newWorkouts: [RunWorkout],
        existingGroups: [WorkoutRouteGroup],
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        representativeLoader: @Sendable (UUID) async throws -> RunWorkout?
    ) async throws -> AssignmentResult {
        let ordered = Self.chronologicallyOrdered(newWorkouts)
        var working: [WorkingGroup] = existingGroups.map { group in
            // A group whose representative summary is missing cannot be
            // matched; it still carries its members and survives the pass.
            let summary = group.representativeSummary
                ?? WorkoutRouteGroupSummary(
                    workoutID: group.pinnedRepresentativeWorkoutID ?? UUID(),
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
            return WorkingGroup(
                group: group,
                representativeSummary: summary,
                representativeWorkout: nil,
                isPinned: group.pinnedRepresentativeWorkoutID != nil
            )
        }

        var assignments: [WorkoutRouteGroupAssignment] = []
        assignments.reserveCapacity(ordered.count)
        var joined = 0
        var created = 0

        for (index, workout) in ordered.enumerated() {
            guard let route = try Self.participatingRoute(
                of: workout,
                index: index,
                totalCount: ordered.count,
                policy: policy,
                progress: progress,
                isCancelled: isCancelled,
                assignments: &assignments
            ) else {
                continue
            }
            let facts = route.facts
            let date = route.date

            // Stage 1 over representative summaries, then stage 2 against
            // loaded representative snapshots. Candidates are evaluated in a
            // deterministic order and the best-scoring match wins.
            var best: (index: Int, outcome: RouteGroupingMatchOutcome)?
            for groupIndex in working.indices {
                guard RouteGroupCandidateFilter.isCandidate(
                    facts,
                    working[groupIndex].representativeSummary.facts,
                    policy: policy
                ) else {
                    continue
                }
                let representativeID = working[groupIndex].representativeSummary.workoutID
                guard let representative = try await representativeLoader(representativeID) else {
                    continue
                }
                let outcome = try matcher.match(
                    workout: workout,
                    workoutFacts: facts,
                    representative: representative,
                    representativeFacts: working[groupIndex].representativeSummary.facts,
                    policy: policy,
                    isCancelled: isCancelled
                )
                guard outcome.matches else { continue }
                best = Self.betterMatch(best, or: (groupIndex, outcome))
            }

            if let best {
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: working[best.index].group.id,
                    algorithmVersion: policy.algorithmVersion
                ))
                joined += 1
                // The effective representative only changes on an unpinned
                // group when the joiner outranks it.
                if !working[best.index].isPinned {
                    let joinerSummary = WorkoutRouteGroupSummary(
                        workoutID: workout.id,
                        startDate: date,
                        facts: facts
                    )
                    if joinerSummary.ranksAbove(working[best.index].representativeSummary) {
                        working[best.index].representativeSummary = joinerSummary
                    }
                }
            } else {
                let group = WorkoutRouteGroup(
                    id: UUID(),
                    name: nil,
                    pinnedRepresentativeWorkoutID: nil,
                    representativeSummary: nil
                )
                working.append(WorkingGroup(
                    group: group,
                    representativeSummary: WorkoutRouteGroupSummary(
                        workoutID: workout.id,
                        startDate: date,
                        facts: facts
                    ),
                    isPinned: false
                ))
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: group.id,
                    algorithmVersion: policy.algorithmVersion
                ))
                created += 1
            }
        }

        progress?(RouteGroupingPassProgress(
            completedCount: ordered.count,
            totalCount: ordered.count,
            currentWorkoutName: ordered.last?.displayName ?? ""
        ))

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

    // MARK: - Full re-cluster

    /// Recomputes every group from scratch over the whole library.
    ///
    /// Workouts are processed in canonical start-date order against current
    /// effective representatives — the same greedy rule as incremental
    /// assignment, replayed from an empty state. User names, materialized
    /// derived names, and pinned representatives carry over when the
    /// referenced workout still clusters into a group; every other decision
    /// (including deliberate removals) is recomputed. `previousAssignments`
    /// — the records the previous groups were built from — decides which
    /// previous group's state a new group keeps when several collapse into
    /// it (see `carryOverManualState`).
    public func recluster(
        workouts: [RunWorkout],
        previousGroups: [WorkoutRouteGroup] = [],
        previousAssignments: [WorkoutRouteGroupAssignment] = [],
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> ReclusterResult {
        let ordered = Self.chronologicallyOrdered(workouts)
        var working: [WorkingGroup] = []
        var assignments: [WorkoutRouteGroupAssignment] = []
        assignments.reserveCapacity(ordered.count)

        for (index, workout) in ordered.enumerated() {
            guard let route = try Self.participatingRoute(
                of: workout,
                index: index,
                totalCount: ordered.count,
                policy: policy,
                progress: progress,
                isCancelled: isCancelled,
                assignments: &assignments
            ) else {
                continue
            }
            let facts = route.facts
            let date = route.date

            var best: (index: Int, outcome: RouteGroupingMatchOutcome)?
            for groupIndex in working.indices {
                guard let representative = working[groupIndex].representativeWorkout else {
                    continue
                }
                let outcome = try matcher.match(
                    workout: workout,
                    workoutFacts: facts,
                    representative: representative,
                    representativeFacts: working[groupIndex].representativeSummary.facts,
                    policy: policy,
                    isCancelled: isCancelled
                )
                guard outcome.matches else { continue }
                best = Self.betterMatch(best, or: (groupIndex, outcome))
            }

            if let best {
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: working[best.index].group.id,
                    algorithmVersion: policy.algorithmVersion
                ))
                let joinerSummary = WorkoutRouteGroupSummary(
                    workoutID: workout.id,
                    startDate: date,
                    facts: facts
                )
                if joinerSummary.ranksAbove(working[best.index].representativeSummary) {
                    working[best.index].representativeSummary = joinerSummary
                    working[best.index].representativeWorkout = workout
                }
            } else {
                working.append(WorkingGroup(
                    group: WorkoutRouteGroup(),
                    representativeSummary: WorkoutRouteGroupSummary(
                        workoutID: workout.id,
                        startDate: date,
                        facts: facts
                    ),
                    representativeWorkout: workout,
                    isPinned: false
                ))
                assignments.append(WorkoutRouteGroupAssignment(
                    workoutID: workout.id,
                    groupID: working[working.count - 1].group.id,
                    algorithmVersion: policy.algorithmVersion
                ))
            }
        }

        progress?(RouteGroupingPassProgress(
            completedCount: ordered.count,
            totalCount: ordered.count,
            currentWorkoutName: ordered.last?.displayName ?? ""
        ))

        var groups = working.map { entry -> WorkoutRouteGroup in
            var group = entry.group
            group.representativeSummary = entry.representativeSummary
            return group
        }
        Self.carryOverManualState(
            from: previousGroups,
            previousAssignments: previousAssignments,
            into: &groups,
            assignments: assignments,
            workoutsByID: Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
        )

        return ReclusterResult(groups: groups, assignments: assignments)
    }

    // MARK: - Shared helpers

    /// The per-workout prelude both passes share. Checks cancellation,
    /// reports progress, and derives the workout's route facts and start
    /// date. A workout that cannot take part in grouping gets an ungrouped
    /// assignment and returns nil.
    private static func participatingRoute(
        of workout: RunWorkout,
        index: Int,
        totalCount: Int,
        policy: RouteGroupingPolicy,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)?,
        isCancelled: @Sendable () -> Bool,
        assignments: inout [WorkoutRouteGroupAssignment]
    ) throws -> (facts: RouteGroupingRouteFacts, date: Date?)? {
        if isCancelled() {
            throw CancellationError()
        }
        progress?(RouteGroupingPassProgress(
            completedCount: index,
            totalCount: totalCount,
            currentWorkoutName: workout.displayName
        ))

        let facts = RouteGroupingRouteFacts(workout: workout)
        let date = WorkoutLibraryEntry.canonicalStartDate(for: workout)

        guard facts.canParticipate(policy: policy) else {
            assignments.append(WorkoutRouteGroupAssignment(
                workoutID: workout.id,
                groupID: nil,
                algorithmVersion: policy.algorithmVersion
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

    /// Transfers user names, materialized derived names, and pinned
    /// representatives from the previous groups into the recomputed ones.
    ///
    /// Each previous group is keyed by a reference workout — its pin, else
    /// its effective representative — and targets the new group that
    /// workout landed in. Each new group accepts at most one transfer, so
    /// when several previous groups collapse into one new group only one
    /// name can survive. The winner is the previous group contributing the
    /// most members to that new group, then the one whose contributed
    /// members start earliest, then the smaller previous id — deterministic
    /// and defensible, where id order alone would be arbitrary. The other
    /// previous groups' names are discarded without notice. A derived name
    /// travels with its group like a user name: it is the group's durable
    /// identity, so a re-cluster never re-derives a name for a group it can
    /// map. New groups nobody claims get a fresh derived name when the
    /// manifest is next repaired, collision-aware against the carried ones.
    private static func carryOverManualState(
        from previousGroups: [WorkoutRouteGroup],
        previousAssignments: [WorkoutRouteGroupAssignment],
        into groups: inout [WorkoutRouteGroup],
        assignments: [WorkoutRouteGroupAssignment],
        workoutsByID: [UUID: RunWorkout]
    ) {
        guard !previousGroups.isEmpty else { return }
        let groupIDByWorkout: [UUID: UUID] = {
            var map: [UUID: UUID] = [:]
            for assignment in assignments {
                if let groupID = assignment.groupID {
                    map[assignment.workoutID] = groupID
                }
            }
            return map
        }()
        var previousMembersByGroup: [UUID: Set<UUID>] = [:]
        for assignment in previousAssignments {
            if let groupID = assignment.groupID {
                previousMembersByGroup[groupID, default: []].insert(assignment.workoutID)
            }
        }

        let winningClaims = Self.winningClaims(
            previousGroups: previousGroups,
            previousMembersByGroup: previousMembersByGroup,
            groupIDByWorkout: groupIDByWorkout,
            workoutsByID: workoutsByID
        )

        for newIndex in groups.indices {
            let newGroupID = groups[newIndex].id
            guard let previous = winningClaims[newGroupID]?.previous else { continue }
            Self.adoptManualState(
                of: previous, into: &groups[newIndex],
                groupIDByWorkout: groupIDByWorkout, workoutsByID: workoutsByID
            )
        }
    }

    /// A previous group's claim on the new group that holds its reference
    /// workout: how many of its members the new group holds, and the
    /// earliest of their start dates.
    private struct ManualStateClaim {
        let previous: WorkoutRouteGroup
        let contributedCount: Int
        let earliestContributedDate: Date?

        func outranks(_ other: ManualStateClaim) -> Bool {
            if contributedCount != other.contributedCount {
                return contributedCount > other.contributedCount
            }
            switch (earliestContributedDate, other.earliestContributedDate) {
            case let (lhs?, rhs?) where lhs != rhs:
                return lhs < rhs
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                return previous.id.uuidString < other.previous.id.uuidString
            }
        }
    }

    /// The outranking previous-group claim on each new group.
    private static func winningClaims(
        previousGroups: [WorkoutRouteGroup],
        previousMembersByGroup: [UUID: Set<UUID>],
        groupIDByWorkout: [UUID: UUID],
        workoutsByID: [UUID: RunWorkout]
    ) -> [UUID: ManualStateClaim] {
        var winningClaims: [UUID: ManualStateClaim] = [:]
        for previous in previousGroups {
            let referenceID = previous.pinnedRepresentativeWorkoutID
                ?? previous.representativeSummary?.workoutID
            guard let referenceID, let newGroupID = groupIDByWorkout[referenceID] else {
                continue
            }
            // The reference is a member by the store's invariant; counting
            // it explicitly keeps the rule meaningful without records.
            let contributed = (previousMembersByGroup[previous.id] ?? [])
                .union([referenceID])
                .filter { groupIDByWorkout[$0] == newGroupID }
            let claim = ManualStateClaim(
                previous: previous,
                contributedCount: contributed.count,
                earliestContributedDate: contributed
                    .compactMap { workoutsByID[$0].flatMap(WorkoutLibraryEntry.canonicalStartDate(for:)) }
                    .min()
            )
            if let current = winningClaims[newGroupID], !claim.outranks(current) {
                continue
            }
            winningClaims[newGroupID] = claim
        }
        return winningClaims
    }

    /// Carries the winning previous group's name, derived name, and pinned
    /// representative (when the pinned workout is still in the new group).
    private static func adoptManualState(
        of previous: WorkoutRouteGroup,
        into group: inout WorkoutRouteGroup,
        groupIDByWorkout: [UUID: UUID],
        workoutsByID: [UUID: RunWorkout]
    ) {
        let newGroupID = group.id
        if let name = previous.name {
            group.name = name
        }
        if let derivedName = previous.derivedName {
            group.derivedName = derivedName
        }
        if let pinned = previous.pinnedRepresentativeWorkoutID,
           let pinnedWorkout = workoutsByID[pinned],
           groupIDByWorkout[pinned] == newGroupID {
            group.pinnedRepresentativeWorkoutID = pinned
            group.representativeSummary = WorkoutRouteGroupSummary(
                workoutID: pinned,
                startDate: WorkoutLibraryEntry.canonicalStartDate(for: pinnedWorkout),
                facts: RouteGroupingRouteFacts(workout: pinnedWorkout)
            )
        }
    }
}
