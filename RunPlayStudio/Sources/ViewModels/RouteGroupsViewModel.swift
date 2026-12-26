import Accelerate
import Foundation
import Observation
import RunPlayCore
import SwiftUI

/// One route-group row in the Routes list.
struct RouteGroupRow: Identifiable, Hashable {
    let id: UUID
    let displayName: String
    let runCount: Int
    let lastRunDate: Date?
    let bestPaceSecondsPerKilometer: Double?
    let medianPaceSecondsPerKilometer: Double?
    let latestPaceSecondsPerKilometer: Double?
    let representativeDistanceMeters: Double
    let userNamed: Bool
}

/// One member run of a route group (detail list).
struct RouteGroupMemberRow: Identifiable, Hashable {
    /// Workout ID.
    let id: UUID
    let workoutName: String
    let date: Date?
    let paceSecondsPerKilometer: Double?
    /// The run traverses the representative's route in the opposite
    /// direction (see `RouteGroupsViewModel.reversalFlags`). A hilly loop
    /// reversed has a different pace profile, so the detail list marks it
    /// rather than leaving an unexplained chart outlier.
    let isReversed: Bool
    let isRepresentative: Bool
}

/// One point on the active-pace-over-date progression chart.
struct RouteGroupProgressionPoint: Identifiable, Hashable {
    /// Workout ID.
    let id: UUID
    let date: Date
    let paceSecondsPerKilometer: Double
}

/// What the Routes workspace needs from the application state.
protocol RouteGroupsHost: AnyObject {
    var workouts: [WorkoutSummary] { get }
    var hasPersistedLibrary: Bool { get }
    func currentOrganizationSnapshot() -> WorkoutLibraryOrganizationSnapshot
    /// Rebuild the library index; returns the organization it applied.
    func syncLibraryIndex() -> WorkoutLibraryOrganizationSnapshot
    func applyHeatmapOrganization(_ organization: WorkoutLibraryOrganizationSnapshot)
    /// Adopt collections rewritten by a route-group mutation before the
    /// organization snapshot is handed to the library and heatmap views.
    func adoptSmartCollections(_ collections: [WorkoutSmartCollection])
    /// Record a completed merge so live filters and restored queries follow
    /// the source group to its surviving target.
    func adoptRouteGroupMerge(sourceID: UUID, into targetID: UUID)
    /// Hand the current organization to the library and heatmap views.
    func scheduleOrganizationRefresh()
    func presentError(_ message: String)
    func reportOrganizationEditError(_ message: String)
}

/// View model for the Routes workspace: the persisted route groups and
/// assignments, derived route-group rows, the selected group's members and
/// progression, the route-group passes (incremental assignment, backfill,
/// re-cluster) and the manual route controls. The library-wide
/// route-groups revision bumps once per pass.
@Observable
final class RouteGroupsViewModel {
    private(set) var rows: [RouteGroupRow] = []
    var selectedGroupID: UUID? {
        didSet {
            if oldValue != selectedGroupID {
                rebuildDetail()
            }
        }
    }
    private(set) var memberRows: [RouteGroupMemberRow] = []
    private(set) var progressionPoints: [RouteGroupProgressionPoint] = []
    private(set) var representativeWorkoutID: UUID?
    /// The representative's route for the map overlay, empty until it loads.
    private(set) var representativeRoute: [RoutePoint] = []
    @ObservationIgnored
    private var representativeRouteTask: Task<Void, Never>?
    /// The workout whose route is in `representativeRoute` or on its way.
    private var representativeRouteID: UUID?
    private(set) var pendingAssignmentCount = 0
    /// Reversal flags per member workout, computed off the main actor, one
    /// member at a time, with the coarse direction probe. Closed loops need the
    /// sequence probe: their start and finish coincide, so endpoint proximity
    /// cannot distinguish direction.
    private(set) var reversalFlags: [UUID: Bool] = [:]

    // Feature-local pass progress. Never a library-wide invalidation token.
    private(set) var isAssigning = false
    private(set) var assignmentCurrentName = ""
    private(set) var isReclustering = false
    private(set) var reclusterCompletedCount = 0
    private(set) var reclusterTotalCount = 0
    private(set) var reclusterCurrentName = ""
    private(set) var lastReclusterSummary: String?

    /// Persisted route groups, kept in step with the library.
    var routeGroups: [WorkoutRouteGroup] = []
    /// Persisted per-workout route-group assignments.
    var routeGroupAssignments: [WorkoutRouteGroupAssignment] = []
    /// Bumps once per finished pass or manual route control.
    private(set) var libraryRevision = 0

    @ObservationIgnored
    weak var host: (any RouteGroupsHost)?
    private let store: (any WorkoutRouteGroupStoring)?
    private let workoutDetails: WorkoutDetailLoader
    /// Handle for the active post-import assignment pass.
    @ObservationIgnored
    private var routeGroupAssignmentTask: Task<Void, Never>?
    /// Handle for the active full re-cluster pass. Internal so tests can await
    /// the pass instead of polling its progress flags.
    @ObservationIgnored
    var routeGroupReclusterTask: Task<Void, Never>?
    /// Handle for the one-off assignment backfill.
    @ObservationIgnored
    private var routeGroupBackfillTask: Task<Void, Never>?

    private var workouts: [WorkoutSummary] = []
    private var workoutsByID: [UUID: WorkoutSummary] = [:]
    private var groups: [WorkoutRouteGroup] = []
    private var assignments: [WorkoutRouteGroupAssignment] = []
    private var assignmentByWorkout: [UUID: WorkoutRouteGroupAssignment] = [:]
    /// Cache key guarding the async reversal pass.
    private var reversalCacheKey: String?
    @ObservationIgnored
    var reversalTask: Task<Void, Never>?

    init(store: (any WorkoutRouteGroupStoring)? = nil, workoutDetails: WorkoutDetailLoader) {
        self.store = store
        self.workoutDetails = workoutDetails
    }

    deinit {
        representativeRouteTask?.cancel()
        reversalTask?.cancel()
        routeGroupAssignmentTask?.cancel()
        routeGroupReclusterTask?.cancel()
        routeGroupBackfillTask?.cancel()
    }

    func bumpLibraryRevision() {
        libraryRevision += 1
    }

    /// Re-derive every row (and the selected detail) from the current
    /// library and organization state.
    func refresh(
        workouts: [WorkoutSummary],
        organization: WorkoutLibraryOrganizationSnapshot
    ) {
        self.workouts = workouts
        self.workoutsByID = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
        self.groups = organization.routeGroups
        self.assignments = organization.routeGroupAssignments
        var indexed: [UUID: WorkoutRouteGroupAssignment] = [:]
        indexed.reserveCapacity(organization.routeGroupAssignments.count)
        for assignment in organization.routeGroupAssignments {
            indexed[assignment.workoutID] = assignment
        }
        assignmentByWorkout = indexed
        pendingAssignmentCount = workouts.filter { indexed[$0.id] == nil }.count

        rebuildRows()
        rebuildDetail()
    }

    // MARK: - Row derivation

    private func rebuildRows() {
        let memberIDsByGroup: [UUID: [UUID]] = {
            var map: [UUID: [UUID]] = [:]
            for assignment in assignments {
                guard let groupID = assignment.groupID else { continue }
                map[groupID, default: []].append(assignment.workoutID)
            }
            return map
        }()

        var built: [RouteGroupRow] = []
        built.reserveCapacity(groups.count)
        // Derived names are set-level: collisions are only visible against the
        // sibling set. Derive once for the whole rebuild and index by id —
        // deriving per row would re-derive the entire set O(n²) times and
        // produce names that ignore one another.
        let derivedNames = WorkoutRouteGroup.derivedDisplayNames(
            for: groups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
        for group in groups {
            let memberIDs = memberIDsByGroup[group.id] ?? []
            let members = memberIDs.compactMap { workoutsByID[$0] }
            let representativeID = effectiveRepresentativeID(for: group, memberIDs: memberIDs)
            let representative = representativeID.flatMap { workoutsByID[$0] }
            let paces = members.compactMap { entry -> Double? in
                let pace = entry.summary.averagePaceSecondsPerKilometer
                return pace.isFinite && pace > 0 ? pace : nil
            }
            let dates = members.compactMap { WorkoutLibraryEntry.canonicalStartDate(for: $0) }
            let displayName = derivedNames[group.id]
                ?? String(localized: "route_group.unnamed", defaultValue: "Route", bundle: .main)
            built.append(RouteGroupRow(
                id: group.id,
                displayName: displayName,
                runCount: members.count,
                lastRunDate: dates.max(),
                bestPaceSecondsPerKilometer: vDSP.bounds(paces)?.minimum,
                medianPaceSecondsPerKilometer: Self.median(of: paces),
                latestPaceSecondsPerKilometer: Self.latestPace(members),
                representativeDistanceMeters: representative?.summary.totalDistanceMeters ?? 0,
                userNamed: !(group.name ?? "").isEmpty
            ))
        }

        // Most-run routes first, then most recently run, then stable id.
        built.sort { lhs, rhs in
            if lhs.runCount != rhs.runCount {
                return lhs.runCount > rhs.runCount
            }
            if lhs.lastRunDate != rhs.lastRunDate {
                return (lhs.lastRunDate ?? .distantPast) > (rhs.lastRunDate ?? .distantPast)
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        rows = built

        if let selectedGroupID, !groups.contains(where: { $0.id == selectedGroupID }) {
            self.selectedGroupID = nil
        }
    }

    private func rebuildDetail() {
        guard let groupID = selectedGroupID,
              let group = groups.first(where: { $0.id == groupID })
        else {
            memberRows = []
            progressionPoints = []
            representativeWorkoutID = nil
            loadRepresentativeRoute(id: nil)
            return
        }

        let memberIDs = assignments.compactMap { assignment -> UUID? in
            assignment.groupID == groupID ? assignment.workoutID : nil
        }
        let representativeID = effectiveRepresentativeID(for: group, memberIDs: memberIDs)

        var members: [RouteGroupMemberRow] = []
        var progression: [RouteGroupProgressionPoint] = []
        members.reserveCapacity(memberIDs.count)
        for workoutID in memberIDs {
            guard let workout = workoutsByID[workoutID] else { continue }
            let pace = workout.summary.averagePaceSecondsPerKilometer
            let validPace = pace.isFinite && pace > 0 ? pace : nil
            members.append(RouteGroupMemberRow(
                id: workoutID,
                workoutName: workout.displayName,
                date: WorkoutLibraryEntry.canonicalStartDate(for: workout),
                paceSecondsPerKilometer: validPace,
                isReversed: reversalFlags[workoutID] ?? false,
                isRepresentative: workoutID == representativeID
            ))
            if let validPace, let date = WorkoutLibraryEntry.canonicalStartDate(for: workout) {
                progression.append(RouteGroupProgressionPoint(
                    id: workoutID,
                    date: date,
                    paceSecondsPerKilometer: validPace
                ))
            }
        }

        // Members newest first; chart points ascend by date.
        members.sort { lhs, rhs in
            let lhsDate = lhs.date ?? .distantPast
            let rhsDate = rhs.date ?? .distantPast
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        progression.sort { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        memberRows = members
        progressionPoints = progression
        representativeWorkoutID = representativeID
        loadRepresentativeRoute(id: representativeID.flatMap { workoutsByID[$0]?.id })
        refreshReversalFlags(
            groupID: groupID,
            representativeID: representativeID,
            memberIDs: memberIDs.filter { workoutsByID[$0] != nil }
        )
    }

    private func loadRepresentativeRoute(id: UUID?) {
        guard id != representativeRouteID else { return }
        representativeRouteTask?.cancel()
        representativeRouteID = id
        representativeRoute = []
        guard let id else { return }
        representativeRouteTask = Task(name: "loadRepresentativeRoute") { [weak self, workoutDetails] in
            let route = try? await workoutDetails.workoutForOneUse(id: id).routePoints
            guard let self, !Task.isCancelled else { return }
            if let route {
                representativeRoute = route
            } else {
                // Not shown, so the next refresh tries again.
                representativeRouteID = nil
            }
        }
    }

    /// Computes member reversal flags off the main actor, one member at a time.
    /// Results publish once for the whole group; the cache key covers
    /// membership and representative identity so pinning a representative
    /// recomputes.
    private func refreshReversalFlags(
        groupID: UUID,
        representativeID: UUID?,
        memberIDs: [UUID]
    ) {
        guard let representativeID, workoutsByID[representativeID] != nil else {
            reversalFlags = [:]
            return
        }
        let key = [
            groupID.uuidString,
            representativeID.uuidString,
            "\(memberIDs.count)"
        ].joined(separator: "|") + "|" + memberIDs.map { $0.uuidString }.sorted().prefix(64).joined(separator: ",")
        if key == reversalCacheKey {
            return
        }
        reversalCacheKey = key
        let flags = reversalFlags
        reversalTask?.cancel()
        reversalTask = Task(name: "detectRouteReversals") { [weak self, workoutDetails] in
            guard let representative = try? await workoutDetails.workoutForOneUse(id: representativeID) else {
                self?.forgetReversals(key: key)
                return
            }
            var computed: [UUID: Bool] = [:]
            var hasUnreadMember = false
            // One route at a time: a group can hold most of the library.
            for memberID in memberIDs {
                if Task.isCancelled { return }
                // An unreadable member is shown without a direction.
                guard let member = try? await workoutDetails.workoutForOneUse(id: memberID) else {
                    hasUnreadMember = true
                    continue
                }
                computed[memberID] = await Self.runsOppositeDirection(
                    member: member,
                    representative: representative
                )
            }
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.mergeReversalFlags(computed, into: flags, key: key)
                // The pass is not complete: the next refresh reads the
                // missing members again.
                if hasUnreadMember {
                    self.forgetReversals(key: key)
                }
            }
        }
    }

    /// The direction probe of one member, off the main actor.
    @concurrent
    private nonisolated static func runsOppositeDirection(
        member: RunWorkout, representative: RunWorkout
    ) async -> Bool {
        RouteGroupingMatcher.memberRunsOppositeDirection(member: member, representative: representative)
    }

    /// Lets the next refresh compute the flags again.
    private func forgetReversals(key: String) {
        if key == reversalCacheKey, !Task.isCancelled {
            reversalCacheKey = nil
        }
    }

    private func mergeReversalFlags(
        _ computed: [UUID: Bool],
        into previous: [UUID: Bool],
        key: String
    ) {
        guard key == reversalCacheKey else { return }
        var merged = computed
        for (id, value) in previous where merged[id] == nil {
            merged[id] = value
        }
        reversalFlags = merged
        // Re-apply the freshly computed flags onto the member rows.
        if memberRows.isEmpty { return }
        memberRows = memberRows.map { row in
            RouteGroupMemberRow(
                id: row.id,
                workoutName: row.workoutName,
                date: row.date,
                paceSecondsPerKilometer: row.paceSecondsPerKilometer,
                isReversed: reversalFlags[row.id] ?? false,
                isRepresentative: row.isRepresentative
            )
        }
    }

    /// The pinned representative when it is still a member, else the cached
    /// derived summary, else the first member.
    private func effectiveRepresentativeID(
        for group: WorkoutRouteGroup,
        memberIDs: [UUID]
    ) -> UUID? {
        if let pinned = group.pinnedRepresentativeWorkoutID,
           memberIDs.contains(pinned) {
            return pinned
        }
        if let summary = group.representativeSummary,
           memberIDs.contains(summary.workoutID) {
            return summary.workoutID
        }
        return memberIDs.first
    }

    /// The summary of the group's representative, whose route the map shows.
    func representativeWorkout(for groupID: UUID) -> WorkoutSummary? {
        guard let group = groups.first(where: { $0.id == groupID }) else { return nil }
        let memberIDs = assignments.compactMap { $0.groupID == groupID ? $0.workoutID : nil }
        guard let id = effectiveRepresentativeID(for: group, memberIDs: memberIDs) else {
            return nil
        }
        return workoutsByID[id]
    }

    // MARK: - Pass progress (feature-local)

    func assignmentStarted() {
        isAssigning = true
    }

    func assignmentProgress(currentWorkoutName: String) {
        assignmentCurrentName = currentWorkoutName
    }

    func assignmentFinished() {
        isAssigning = false
        assignmentCurrentName = ""
    }

    func reclusterStarted(totalCount: Int) {
        isReclustering = true
        reclusterCompletedCount = 0
        reclusterTotalCount = totalCount
        reclusterCurrentName = ""
    }

    func reclusterProgress(
        completedCount: Int,
        totalCount: Int,
        currentWorkoutName: String
    ) {
        reclusterCompletedCount = completedCount
        reclusterTotalCount = totalCount
        reclusterCurrentName = currentWorkoutName
    }

    func reclusterFinished(summary: String?) {
        isReclustering = false
        reclusterCurrentName = ""
        lastReclusterSummary = summary
    }

    // MARK: - Geometry helpers

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[middle]
        }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }

    private static func latestPace(_ members: [WorkoutSummary]) -> Double? {
        let dated = members.compactMap { workout -> (Date, Double)? in
            let pace = workout.summary.averagePaceSecondsPerKilometer
            guard pace.isFinite, pace > 0,
                  let date = WorkoutLibraryEntry.canonicalStartDate(for: workout)
            else { return nil }
            return (date, pace)
        }
        return dated.max { $0.0 < $1.0 }?.1
    }
}

// MARK: - Route-group passes and manual controls

extension RouteGroupsViewModel {
    /// Re-derive route-group rows from the current library and organization.
    func refreshRouteGroups() {
        guard let host else { return }
        refresh(
            workouts: host.workouts,
            organization: host.currentOrganizationSnapshot()
        )
    }

    /// Asynchronously assign recently imported workouts to route groups.
    ///
    /// Runs after the import commit; an interrupted pass leaves those
    /// workouts without assignment records (the nil marker), and the next
    /// pass retries them. The library-wide route-groups revision bumps once,
    /// when the pass finishes.
    func startRouteGroupAssignment(for workoutIDs: [UUID]) {
        guard routeGroupAssignmentTask == nil,
              let store,
              host?.hasPersistedLibrary == true,
              !workoutIDs.isEmpty else {
            return
        }
        assignmentStarted()
        let progress = makeRouteGroupProgressHandler()
        routeGroupAssignmentTask = Task(name: "assignRouteGroups") { [weak self] in
            let result = try? await store.assignRouteGroups(
                for: workoutIDs,
                policy: .default,
                progress: progress
            )
            self?.finishRouteGroupAssignmentPass(result)
        }
    }

    /// Start the one-off backfill for workouts with no assignment record.
    /// Auto-starts the first time Routes opens with pending work.
    func startRouteGroupBackfillIfNeeded() {
        guard routeGroupBackfillTask == nil,
              routeGroupAssignmentTask == nil,
              let store,
              host?.hasPersistedLibrary == true,
              pendingAssignmentCount > 0 else {
            return
        }
        assignmentStarted()
        let progress = makeRouteGroupProgressHandler()
        routeGroupBackfillTask = Task(name: "backfillRouteGroups") { [weak self] in
            let result = try? await store.backfillRouteGroupAssignments(policy: .default, progress: progress)
            self?.routeGroupBackfillTask = nil
            self?.finishRouteGroupAssignmentPass(result)
        }
    }

    private func makeRouteGroupProgressHandler() -> @Sendable (RouteGroupingPassProgress) -> Void {
        { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                self.assignmentProgress(
                    currentWorkoutName: update.currentWorkoutName
                )
            }
        }
    }

    private func finishRouteGroupAssignmentPass(
        _ result: WorkoutLibraryStoreActor.RouteGroupAssignmentPassResult?
    ) {
        routeGroupAssignmentTask = nil
        assignmentFinished()
        if let result {
            applyRouteGroupPassResult(
                groups: result.groups,
                assignments: result.assignments
            )
        }
        if !isRouteGroupPassRunning {
            bumpLibraryRevision()
            refreshRouteGroups()
        }
    }

    /// Run a full re-cluster with progress and cancellation. A cancelled or
    /// failed pass leaves the previous groups untouched in the library and
    /// in memory; the visible list is only replaced on success.
    func reclusterRouteGroups() {
        guard routeGroupReclusterTask == nil,
              let store,
              let host,
              host.hasPersistedLibrary,
              !host.workouts.isEmpty else {
            return
        }
        reclusterStarted(totalCount: host.workouts.count)
        let progress: @Sendable (RouteGroupingPassProgress) -> Void = { [weak self] update in
            guard let self else { return }
            Task { @MainActor in
                self.reclusterProgress(
                    completedCount: update.completedCount,
                    totalCount: update.totalCount,
                    currentWorkoutName: update.currentWorkoutName
                )
            }
        }
        routeGroupReclusterTask = Task(name: "reclusterRouteGroups") { [weak self] in
            do {
                let result = try await store.reclusterRouteGroups(policy: .default, progress: progress)
                self?.applyRouteGroupPassResult(
                    groups: result.groups,
                    assignments: result.assignments
                )
                self?.reclusterFinished(summary: Self.reclusterSummary(
                    groupCount: result.groups.count,
                    assignments: result.assignments
                ))
                self?.bumpLibraryRevision()
                self?.refreshRouteGroups()
            } catch is CancellationError {
                self?.reclusterFinished(summary: nil)
            } catch {
                self?.reclusterFinished(summary: nil)
                self?.host?.presentError(studioLocalized("Could not re-cluster routes; the previous routes are unchanged: \(error.localizedDescription)"))
            }
            self?.routeGroupReclusterTask = nil
        }
    }

    /// The runs that are on a route, not every run the pass looked at.
    static func reclusterSummary(groupCount: Int, assignments: [WorkoutRouteGroupAssignment]) -> String {
        studioLocalized("\(assignments.count { $0.groupID != nil }) runs on \(groupCount) routes")
    }

    /// Whether a route-group pass is currently running.
    var isRouteGroupPassRunning: Bool {
        routeGroupAssignmentTask != nil
            || routeGroupBackfillTask != nil
            || routeGroupReclusterTask != nil
    }

    /// Cancel the active full re-cluster. The previous groups stay intact.
    func cancelRouteGroupRecluster() {
        routeGroupReclusterTask?.cancel()
    }

    /// Apply a pass result to in-memory organization state and rebuild the
    /// All Runs entries that carry route membership.
    func applyRouteGroupPassResult(
        groups: [WorkoutRouteGroup],
        assignments: [WorkoutRouteGroupAssignment]
    ) {
        routeGroups = groups
        routeGroupAssignments = assignments
        guard let host else { return }
        let organization = host.syncLibraryIndex()
        // The heatmap route picker reads the heatmap view model's own copy
        // of the organization; without this hand-off a group created by the
        // post-import pass (or a re-cluster) reaches the All Runs filter but
        // not the picker.
        host.applyHeatmapOrganization(organization)
    }

    /// Reload route-group organization from the library after the
    /// actor mutated it (deletion, manual controls).
    func refreshRouteGroupOrganization() async {
        guard let store else { return }
        guard let organization = await store.organizationSnapshot() else { return }
        routeGroups = organization.routeGroups
        routeGroupAssignments = organization.routeGroupAssignments
        host?.adoptSmartCollections(organization.smartCollections)
        host?.scheduleOrganizationRefresh()
        bumpLibraryRevision()
        refreshRouteGroups()
    }

    // MARK: - Route group manual controls

    func renameRouteGroup(id: UUID, name: String?) async {
        guard let store else { return }
        do {
            try await store.renameRouteGroup(id: id, name: name)
            await refreshRouteGroupOrganization()
        } catch {
            host?.reportOrganizationEditError(error.localizedDescription)
        }
    }

    func mergeRouteGroups(sourceID: UUID, into targetID: UUID) async {
        guard let store else { return }
        let selectTarget = selectedGroupID == sourceID
        do {
            try await store.mergeRouteGroups(sourceID: sourceID, into: targetID)
            host?.adoptRouteGroupMerge(sourceID: sourceID, into: targetID)
            if selectTarget {
                selectedGroupID = targetID
            }
            await refreshRouteGroupOrganization()
        } catch {
            host?.reportOrganizationEditError(error.localizedDescription)
        }
    }

    func removeWorkoutFromRouteGroup(workoutID: UUID) async {
        guard let store else { return }
        do {
            try await store.removeWorkoutFromRouteGroup(workoutID: workoutID)
            await refreshRouteGroupOrganization()
        } catch {
            host?.reportOrganizationEditError(error.localizedDescription)
        }
    }

    func pinRouteGroupRepresentative(groupID: UUID, workoutID: UUID) async {
        guard let store else { return }
        do {
            try await store.pinRouteGroupRepresentative(groupID: groupID, workoutID: workoutID)
            await refreshRouteGroupOrganization()
        } catch {
            host?.reportOrganizationEditError(error.localizedDescription)
        }
    }
}
