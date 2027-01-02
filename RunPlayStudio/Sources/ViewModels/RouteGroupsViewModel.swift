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
    let isRepresentative: Bool
}

/// One point on the active-pace-over-date progression chart.
struct RouteGroupProgressionPoint: Identifiable, Hashable {
    /// Workout ID.
    let id: UUID
    let date: Date
    let paceSecondsPerKilometer: Double
}

/// View model for the Routes workspace: the persisted route groups and
/// assignments, derived route-group rows, the selected group's members and
/// progression, the route-group passes (incremental assignment, backfill)
/// and the manual route controls. The library-wide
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

    // Feature-local pass progress. Never a library-wide invalidation token.
    private(set) var isAssigning = false

    /// Persisted route groups, kept in step with the library.
    var routeGroups: [WorkoutRouteGroup] = []
    /// Persisted per-workout route-group assignments.
    var routeGroupAssignments: [WorkoutRouteGroupAssignment] = []
    /// Bumps once per finished pass or manual route control.
    private(set) var libraryRevision = 0

    @ObservationIgnored
    weak var host: AppState?
    /// Records merges and removals for Undo, and runs them in the order the
    /// user asked for them.
    @ObservationIgnored
    var undo = LibraryUndoModel()
    private let store: (any WorkoutRouteGroupStoring)?
    private let workoutDetails: WorkoutDetailLoader
    /// Handle for the active post-import assignment pass.
    @ObservationIgnored
    private var routeGroupAssignmentTask: Task<Void, Never>?
    /// Handle for the one-off assignment backfill.
    @ObservationIgnored
    private var routeGroupBackfillTask: Task<Void, Never>?

    private var workouts: [WorkoutSummary] = []
    private var workoutsByID: [UUID: WorkoutSummary] = [:]
    private var groups: [WorkoutRouteGroup] = []
    private var assignments: [WorkoutRouteGroupAssignment] = []

    init(store: (any WorkoutRouteGroupStoring)? = nil, workoutDetails: WorkoutDetailLoader) {
        self.store = store
        self.workoutDetails = workoutDetails
    }

    deinit {
        representativeRouteTask?.cancel()
        routeGroupAssignmentTask?.cancel()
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
        for group in groups {
            let memberIDs = memberIDsByGroup[group.id] ?? []
            let members = memberIDs.compactMap { workoutsByID[$0] }
            let representativeID = representativeID(for: group, memberIDs: memberIDs)
            let representative = representativeID.flatMap { workoutsByID[$0] }
            let paces = members.compactMap { entry -> Double? in
                let pace = entry.summary.averagePaceSecondsPerKilometer
                return pace.isFinite && pace > 0 ? pace : nil
            }
            let dates = members.compactMap { WorkoutLibraryEntry.canonicalStartDate(for: $0) }
            built.append(RouteGroupRow(
                id: group.id,
                displayName: group.displayName,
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
        let representativeID = representativeID(for: group, memberIDs: memberIDs)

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

    /// The cached representative when it is still a member, else the first
    /// member.
    private func representativeID(
        for group: WorkoutRouteGroup,
        memberIDs: [UUID]
    ) -> UUID? {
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
        guard let id = representativeID(for: group, memberIDs: memberIDs) else {
            return nil
        }
        return workoutsByID[id]
    }

    // MARK: - Pass progress (feature-local)

    func assignmentStarted() {
        isAssigning = true
    }

    func assignmentFinished() {
        isAssigning = false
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
        routeGroupAssignmentTask = Task(name: "assignRouteGroups") { [weak self] in
            let result = try? await store.assignRouteGroups(for: workoutIDs, policy: .default)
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
        routeGroupBackfillTask = Task(name: "backfillRouteGroups") { [weak self] in
            let result = try? await store.backfillRouteGroupAssignments(policy: .default)
            self?.routeGroupBackfillTask = nil
            self?.finishRouteGroupAssignmentPass(result)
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

    /// Whether a route-group pass is currently running.
    var isRouteGroupPassRunning: Bool {
        routeGroupAssignmentTask != nil || routeGroupBackfillTask != nil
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
        // post-import pass reaches the All Runs filter but not the picker.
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
            host?.presentError(error.localizedDescription)
        }
    }

    func mergeRouteGroups(sourceID: UUID, into targetID: UUID) async {
        guard let store else { return }
        await edit(
            named: studioLocalized("Merge Routes"),
            make: { [weak self] in
                let merge = try await store.mergeRouteGroups(sourceID: sourceID, into: targetID)
                guard let self else { return merge }
                let selectTarget = selectedGroupID == sourceID
                host?.adoptRouteGroupMerge(sourceID: sourceID, into: targetID)
                if selectTarget {
                    selectedGroupID = targetID
                }
                return merge
            },
            takeBack: { try await store.undoRouteGroupMerge($0) }
        )
    }

    func removeWorkoutFromRouteGroup(workoutID: UUID) async {
        guard let store else { return }
        await edit(
            named: studioLocalized("Remove from Route"),
            make: { try await store.removeWorkoutFromRouteGroup(workoutID: workoutID) },
            takeBack: { try await store.undoRouteGroupRemoval($0) }
        )
    }

    /// Makes one edit of the route groups and records it for Undo. `make`
    /// returns what `takeBack` needs, or nil when it changed nothing. A redo
    /// makes the edit again, so each undo takes back the latest one.
    private func edit<Change: Sendable>(
        named actionName: String,
        make: @escaping () async throws -> Change?,
        takeBack: @escaping (Change) async throws -> Void
    ) async {
        await undo.inOrder { [self] in
            var latest: (change: Change, views: RouteViewsChange)?
            let perform: () async throws -> Bool = { [weak self] in
                guard let self else { return false }
                let before = routeViews
                guard let change = try await make() else { return false }
                await refreshRouteGroupOrganization()
                latest = (change, RouteViewsChange(before: before, after: routeViews))
                return true
            }
            do {
                guard try await perform() else { return }
            } catch {
                host?.presentError(error.localizedDescription)
                return
            }
            undo.record(
                actionName,
                undo: { [weak self] in
                    guard let self, let edit = latest else { return false }
                    do { try await takeBack(edit.change) } catch { return false }
                    await refreshRouteGroupOrganization()
                    restore(edit.views)
                    return true
                },
                redo: { (try? await perform()) ?? false }
            )
        }
    }

    /// The route choices on screen that an edit of the route groups can move.
    private struct RouteViews {
        var selectedGroupID: UUID?
        var library: WorkoutLibraryViewModel.RouteFilterState?
        var heatmap: PersonalHeatmapViewModel.RouteFilterState?
    }

    private struct RouteViewsChange {
        let before: RouteViews
        let after: RouteViews
    }

    private var routeViews: RouteViews {
        RouteViews(
            selectedGroupID: selectedGroupID,
            library: host?.workoutLibrary.routeFilterState,
            heatmap: host?.personalHeatmap.routeFilterState
        )
    }

    /// Gives each view the route it showed before the edit, unless the user
    /// has chosen another one since.
    private func restore(_ change: RouteViewsChange) {
        if selectedGroupID == change.after.selectedGroupID {
            selectedGroupID = change.before.selectedGroupID
        }
        if let before = change.before.library, let after = change.after.library {
            host?.workoutLibrary.restoreRouteFilter(before, ifStill: after)
        }
        if let before = change.before.heatmap, let after = change.after.heatmap {
            host?.personalHeatmap.restoreRouteFilter(before, ifStill: after)
        }
    }
}
