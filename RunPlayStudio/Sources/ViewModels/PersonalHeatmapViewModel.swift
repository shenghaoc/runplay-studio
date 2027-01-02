import Foundation
import Observation
import RunPlayCore
import SwiftUI

/// UI-facing state for the personal heatmap workspace.
enum PersonalHeatmapLoadState: Equatable {
    case idle
    case loading
    case ready
    case empty(PersonalHeatmapEmptyReason)
    case failed(String)
}

enum PersonalHeatmapEmptyReason: Equatable {
    /// Library has no GPS workouts at all.
    case noGPSWorkouts
    /// Filters excluded every workout (date range, etc.).
    case filterExcludedAll
    /// Aggregation produced no cells (e.g. all invalid geometry).
    case noCells
}

/// User-facing date preset for the heatmap filter bar.
enum PersonalHeatmapDatePreset: String, CaseIterable, Identifiable, Hashable {
    case allTime
    case last30Days
    case last90Days
    case currentYear
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allTime: return studioLocalized("All Time")
        case .last30Days: return studioLocalized("Last 30 Days")
        case .last90Days: return studioLocalized("Last 90 Days")
        case .currentYear: return studioLocalized("This Year")
        case .custom: return studioLocalized("Custom")
        }
    }
}

/// Strongly typed cache / request key so library content changes invalidate.
struct PersonalHeatmapRequestKey: Hashable, Sendable {
    /// The fields that make one workout's contribution to the heatmap stale.
    ///
    /// Shared with the workspace view's `libraryRevision`, so the view
    /// invalidates on exactly what this key re-keys on.
    struct WorkoutRevision: Hashable, Sendable {
        let id: UUID
        let pointCount: Int
        let firstPointID: UUID?
        let lastPointID: UUID?
        let startDate: Date?

        init(_ workout: WorkoutSummary) {
            self.id = workout.id
            self.pointCount = workout.pointCount
            self.firstPointID = workout.firstPointID
            self.lastPointID = workout.lastPointID
            self.startDate = workout.metadata.startDate
        }
    }

    let workouts: [WorkoutRevision]
    let datePreset: PersonalHeatmapDatePreset
    let customStart: Date?
    let customEnd: Date?
    let resolution: PersonalHeatmapResolution
    let minimumWorkoutCount: Int
    /// Resolved "now" used for relative date filters (injected for testability).
    /// Floored to the hour so relative-filter cache keys stay stable within a session hour.
    let now: Date

    init(
        workouts: [WorkoutSummary],
        datePreset: PersonalHeatmapDatePreset,
        customStart: Date?,
        customEnd: Date?,
        resolution: PersonalHeatmapResolution,
        minimumWorkoutCount: Int,
        now: Date
    ) {
        self.workouts = workouts.map(WorkoutRevision.init)
        self.datePreset = datePreset
        self.customStart = customStart
        self.customEnd = customEnd
        self.resolution = resolution
        self.minimumWorkoutCount = minimumWorkoutCount
        self.now = now
    }
}

/// Protocol for injectable heatmap building (production + tests).
nonisolated protocol PersonalHeatmapBuilding: Sendable {
    func build(
        routes: PersonalHeatmapRoutes,
        configuration: PersonalHeatmapConfiguration,
        isCancelled: @Sendable () -> Bool
    ) throws -> PersonalHeatmapSnapshot
}

extension PersonalHeatmapBuilder: PersonalHeatmapBuilding {}

/// Dedicated view model for the Personal Heatmap workspace.
///
/// Owns filter selections, background aggregation, stale-request suppression,
/// and an in-memory cache. Does not block global app interaction.
@Observable
final class PersonalHeatmapViewModel {
    private(set) var loadState: PersonalHeatmapLoadState = .idle
    private(set) var snapshot: PersonalHeatmapSnapshot?
    /// How many runs are missing from `snapshot` because the library could not
    /// read them.
    private(set) var unreadableRunCount = 0
    private(set) var mapAreas: [RouteMapArea] = []
    private(set) var isComputing = false

    var datePreset: PersonalHeatmapDatePreset = .allTime
    var customStartDate: Date
    var customEndDate: Date
    var resolution: PersonalHeatmapResolution = .standard
    var minimumWorkoutCount: Int = 1
    /// Route-group restriction. Membership filtering happens on the input
    /// workout list before aggregation, so the cache key (which
    /// covers the workout set) keys route-filtered builds correctly.
    var routeFilter: WorkoutLibraryRouteFilter = .anyRoute
    /// Route groups offered by the filter menu.
    private(set) var routeGroups: [WorkoutRouteGroup] = []

    /// Fit-request counter for the map canvas.
    var fitRequest: Int = 0

    private let workoutDetails: WorkoutDetailLoader
    private let builder: any PersonalHeatmapBuilding
    private let calendar: Calendar
    private let announcementPolicy: AccessibilityAnnouncementPolicy
    @ObservationIgnored
    var computeTask: Task<Void, Never>?
    private var cache: [PersonalHeatmapRequestKey: PersonalHeatmapSnapshot] = [:]
    private var routeGroupIDByWorkout: [UUID: UUID] = [:]
    /// Merged-away groups seen in this session, following chained merges.
    private var mergedRouteGroupTargets: [UUID: UUID] = [:]
    private var lastKey: PersonalHeatmapRequestKey?
    /// Tracks whether the published snapshot has already been fitted for this key.
    private var fittedKey: PersonalHeatmapRequestKey?
    /// Injectable clock for relative date filters.
    var nowProvider: () -> Date = { Date() }

    static let minimumRepeatOptions = [1, 2, 3, 5]

    /// Selectable range for the custom-range start picker: never later than
    /// the end date, so an inverted range cannot be expressed in the UI.
    var customStartRange: PartialRangeThrough<Date> { ...customEndDate }

    /// Selectable range for the custom-range end picker: never earlier than
    /// the start date.
    var customEndRange: PartialRangeFrom<Date> { customStartDate... }

    init(
        workoutDetails: WorkoutDetailLoader,
        builder: any PersonalHeatmapBuilding = PersonalHeatmapBuilder(),
        calendar: Calendar = .current,
        now: Date = Date(),
        announcementPolicy: AccessibilityAnnouncementPolicy
    ) {
        self.workoutDetails = workoutDetails
        self.builder = builder
        self.calendar = calendar
        self.announcementPolicy = announcementPolicy
        self.customStartDate = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        self.customEndDate = now
    }

    /// Record a completed merge so the live filter resolves the source
    /// group to its surviving target.
    func redirectMergedRouteGroup(sourceID: UUID, into targetID: UUID) {
        var targets = mergedRouteGroupTargets
        for (source, currentTarget) in targets where currentTarget == sourceID {
            targets[source] = targetID
        }
        targets[sourceID] = targetID
        mergedRouteGroupTargets = targets
        routeFilter = WorkoutLibraryViewModel.redirectingMergedGroup(
            from: routeFilter,
            known: routeGroups,
            mergedTargets: targets
        )
    }

    /// The route filter, and the merges it follows.
    struct RouteFilterState {
        let filter: WorkoutLibraryRouteFilter
        let mergedTargets: [UUID: UUID]
    }

    var routeFilterState: RouteFilterState {
        RouteFilterState(filter: routeFilter, mergedTargets: mergedRouteGroupTargets)
    }

    /// Forgets the merges recorded since `earlier`, and brings its filter back
    /// unless the user has changed the filter since `later`.
    func restoreRouteFilter(_ earlier: RouteFilterState, ifStill later: RouteFilterState) {
        mergedRouteGroupTargets = earlier.mergedTargets
        if routeFilter == later.filter, routeFilter != earlier.filter {
            routeFilter = earlier.filter
        }
    }

    /// Cache route-group membership for the route filter. Called with every
    /// organization update; a stale group selection resets to Any Route, or
    /// follows its merge target.
    func applyOrganization(_ organization: WorkoutLibraryOrganizationSnapshot) {
        routeGroups = organization.routeGroups
        var map: [UUID: UUID] = [:]
        map.reserveCapacity(organization.routeGroupAssignments.count)
        for assignment in organization.routeGroupAssignments {
            if let groupID = assignment.groupID {
                map[assignment.workoutID] = groupID
            }
        }
        routeGroupIDByWorkout = map
        if case .group(let groupID) = routeFilter,
           !routeGroups.contains(where: { $0.id == groupID }) {
            routeFilter = WorkoutLibraryViewModel.redirectingMergedGroup(
                from: routeFilter,
                known: routeGroups,
                mergedTargets: mergedRouteGroupTargets
            )
        }
    }

    deinit {
        computeTask?.cancel()
    }

    /// Cancel in-flight work when leaving the heatmap workspace.
    func cancel() {
        computeTask?.cancel()
        computeTask = nil
        isComputing = false
        // Force a fresh fit when the map surface is recreated on re-entry.
        fittedKey = nil
        if loadState == .loading {
            loadState = snapshot == nil ? .idle : .ready
        }
    }

    /// Recompute when the library or filters change.
    ///
    /// `force` rebuilds even when the key is unchanged, for callers that have
    /// invalidated something the key cannot see — `retry` after dropping the
    /// cache entry.
    func refresh(workouts: [WorkoutSummary], force: Bool = false) {
        let now = nowProvider()
        let inputWorkouts = routeFiltered(workouts)
        // Ordered the same way `makeConfiguration` orders them, so a range and
        // its inversion share one cache entry instead of building twice for
        // the same filter.
        let orderedStart = min(customStartDate, customEndDate)
        let orderedEnd = max(customStartDate, customEndDate)
        let key = PersonalHeatmapRequestKey(
            workouts: inputWorkouts,
            datePreset: datePreset,
            customStart: datePreset == .custom ? startOfDay(orderedStart) : nil,
            customEnd: datePreset == .custom ? endOfDay(orderedEnd) : nil,
            resolution: resolution,
            minimumWorkoutCount: minimumWorkoutCount,
            now: cacheNow(for: datePreset, now: now)
        )

        // One user action reaches here more than once: `resetFilters` mutates
        // four published filters and then refreshes, so its own call plus one
        // `onChange` per property is up to five requests for the same key. Without
        // this guard each would cancel and restart the build the one before it
        // just started.
        if !force, key == lastKey, isRequestSettled(for: key) {
            return
        }

        // A cached result can supersede an expensive detached build just as a
        // cache miss can. Always stop the old request before publishing the
        // cached snapshot, otherwise its cooperative work continues needlessly.
        lastKey = key
        computeTask?.cancel()
        computeTask = nil

        if let cached = cache[key] {
            apply(HeatmapBuild(snapshot: cached), key: key, requestFit: fittedKey != key)
            return
        }

        // Retain previous snapshot while recomputing when filters change.

        isComputing = true
        loadState = .loading

        let configuration = makeConfiguration(now: now)
        let builder = self.builder
        let workoutDetails = self.workoutDetails
        let routes = PersonalHeatmapRoutes(workouts: inputWorkouts, dateFilter: configuration.dateFilter)

        computeTask = Task(name: "computeHeatmap") { [weak self] in
            let result: Result<HeatmapBuild, Error>
            do {
                let (routes, unreadableRunCount) = try await Self.read(routes, from: workoutDetails)
                try Task.checkCancellation()
                let build = Task.detached(name: "buildHeatmapSnapshot", priority: .userInitiated) {
                    try builder.build(
                        routes: routes,
                        configuration: configuration,
                        isCancelled: { Task.isCancelled }
                    )
                }
                let snapshot = try await withTaskCancellationHandler {
                    try await build.value
                } onCancel: {
                    build.cancel()
                }
                result = .success(HeatmapBuild(snapshot: snapshot, unreadableRunCount: unreadableRunCount))
            } catch {
                result = .failure(error)
            }

            guard let self else { return }
            // Ignore superseded or cancelled requests — do not publish stale work.
            guard self.lastKey == key, !Task.isCancelled else { return }

            self.publish(result, key: key)
        }
    }

    /// Reads the routes a build needs, a few workouts at a time, off the main
    /// actor. While one batch is appended the next ones are read, so the store
    /// stays busy. Each workout is released once its route is appended, so the
    /// build holds compact coordinates rather than the workouts.
    ///
    /// A workout that cannot be read adds no route and is counted. When none
    /// can be read, the build fails with the reason.
    ///
    /// The batches are child tasks of the caller: cancelling the build's task
    /// cancels every read in flight, and a cancelled build starts no read.
    @concurrent
    nonisolated private static func read(
        _ routes: PersonalHeatmapRoutes,
        from workoutDetails: WorkoutDetailLoader
    ) async throws -> (routes: PersonalHeatmapRoutes, unreadableRunCount: Int) {
        let ids = routes.workoutIDsToRead
        let batches = stride(from: 0, to: ids.count, by: readBatchSize).map {
            Array(ids[$0..<min($0 + readBatchSize, ids.count)])
        }
        let isCancelled: @Sendable () -> Bool = { Task.isCancelled }
        return try await withThrowingTaskGroup(of: (Int, HeatmapBatch).self) { group in
            var routes = routes
            var unreadableRunCount = 0
            var started = 0
            var appended = 0
            var read: [Int: HeatmapBatch] = [:]
            while appended < batches.count {
                if isCancelled() { throw CancellationError() }
                while started < batches.count, started - appended < batchesInFlight {
                    let index = started
                    let batch = batches[index]
                    group.addTask(name: "readHeatmapRoutes") { (index, try await readBatch(batch, from: workoutDetails)) }
                    started += 1
                }
                guard let (index, batch) = try await group.next() else { break }
                read[index] = batch
                // Batches end in any order; routes are appended in order.
                while let batch = read.removeValue(forKey: appended) {
                    for workout in batch.workouts {
                        try routes.append(workout, isCancelled: isCancelled)
                    }
                    unreadableRunCount += batch.unreadableRunCount
                    if let error = batch.error, unreadableRunCount == ids.count { throw error }
                    appended += 1
                }
            }
            return (routes, unreadableRunCount)
        }
    }

    /// Reads one batch. One damaged workout fails the whole read, so the batch
    /// is then read one workout at a time.
    @concurrent
    nonisolated private static func readBatch(
        _ ids: [UUID],
        from workoutDetails: WorkoutDetailLoader
    ) async throws -> HeatmapBatch {
        do {
            return HeatmapBatch(workouts: try await workoutDetails.workouts(ids: ids))
        } catch let error as WorkoutLibraryError where error.concernsOneWorkout {
            var batch = HeatmapBatch()
            for id in ids {
                try Task.checkCancellation()
                do {
                    batch.workouts.append(try await workoutDetails.workoutForOneUse(id: id))
                } catch let error as WorkoutLibraryError where error.concernsOneWorkout {
                    // The routes need every workout in order; this one is empty.
                    batch.workouts.append(RunWorkout(id: id))
                    batch.unreadableRunCount += 1
                    batch.error = error
                }
            }
            return batch
        }
    }

    /// Batches read or waiting to be appended at once.
    nonisolated private static let batchesInFlight = 3

    /// Workouts read at once: the store decodes up to eight runs in parallel.
    nonisolated private static let readBatchSize = 8

    /// The workouts the route filter keeps.
    private func routeFiltered(_ workouts: [WorkoutSummary]) -> [WorkoutSummary] {
        switch routeFilter {
        case .anyRoute:
            return workouts
        case .ungroupedOnly:
            return workouts.filter { routeGroupIDByWorkout[$0.id] == nil }
        case .group(let groupID):
            return workouts.filter { routeGroupIDByWorkout[$0.id] == groupID }
        }
    }

    /// Caches and shows a built snapshot, or ends a cancelled or failed build.
    private func publish(_ result: Result<HeatmapBuild, Error>, key: PersonalHeatmapRequestKey) {
        switch result {
        case .success(let build):
            // A run that could not be read is read again by the next build.
            if build.unreadableRunCount == 0 {
                // Bound cache size.
                if cache.count >= 12 { cache.removeAll(keepingCapacity: true) }
                cache[key] = build.snapshot
            }
            apply(build, key: key, requestFit: true)
        case .failure(let error):
            if error is CancellationError {
                isComputing = false
                if snapshot != nil {
                    loadState = .ready
                } else if loadState == .loading {
                    loadState = .idle
                }
                return
            }
            isComputing = false
            loadState = .failed(error.localizedDescription)
        }
    }

    func retry(workouts: [WorkoutSummary]) {
        if let key = lastKey {
            cache.removeValue(forKey: key)
        }
        refresh(workouts: workouts, force: true)
    }

    func requestFit() {
        fitRequest += 1
    }

    func resetFilters(workouts: [WorkoutSummary]) {
        datePreset = .allTime
        resolution = .standard
        minimumWorkoutCount = 1
        routeFilter = .anyRoute
        refresh(workouts: workouts)
    }

    // MARK: - Private

    /// True when repeating a request for `key` would only restart work that is
    /// already in flight or already on screen.
    ///
    /// A snapshot that has not been fitted for this key is deliberately *not*
    /// settled: `cancel()` clears `fittedKey` so that re-entering the
    /// workspace re-fits the recreated map surface.
    ///
    /// An empty result is settled too — `apply` marks it fitted — so a burst
    /// of duplicate refreshes cannot re-announce "0 runs" once per arrival.
    /// A failure is never settled, even when `fittedKey` still names the key
    /// from before a `retry`.
    private func isRequestSettled(for key: PersonalHeatmapRequestKey) -> Bool {
        if isComputing { return true }
        guard snapshot != nil, fittedKey == key else { return false }
        switch loadState {
        case .ready, .empty:
            return true
        case .idle, .loading, .failed:
            return false
        }
    }

    private func apply(_ build: HeatmapBuild, key: PersonalHeatmapRequestKey, requestFit: Bool) {
        let snapshot = build.snapshot
        self.snapshot = snapshot
        self.unreadableRunCount = build.unreadableRunCount
        self.mapAreas = RouteMapContent.areas(from: snapshot)
        self.isComputing = false
        self.lastKey = key

        if snapshot.cells.isEmpty {
            if key.workouts.isEmpty || key.workouts.allSatisfy({ $0.pointCount == 0 }) {
                loadState = .empty(.noGPSWorkouts)
            } else if snapshot.statistics.includedWorkoutCount == 0 {
                loadState = .empty(.filterExcludedAll)
            } else {
                loadState = .empty(.noCells)
            }
            fittedKey = key
        } else {
            loadState = .ready
            if requestFit {
                fitRequest += 1
                fittedKey = key
            }
        }
        announcementPolicy.handle(
            .heatmapReady(runCount: snapshot.statistics.includedWorkoutCount)
        )
    }

    private func makeConfiguration(now: Date) -> PersonalHeatmapConfiguration {
        let filter: PersonalHeatmapDateFilter
        switch datePreset {
        case .allTime:
            filter = .allTime
        case .last30Days:
            filter = .lastDays(30, now: now, calendar: calendar)
        case .last90Days:
            filter = .lastDays(90, now: now, calendar: calendar)
        case .currentYear:
            filter = .currentCalendarYear(now: now, calendar: calendar)
        case .custom:
            let start = startOfDay(min(customStartDate, customEndDate))
            let end = endOfDay(max(customStartDate, customEndDate))
            filter = .range(start: start, end: end)
        }

        return PersonalHeatmapConfiguration(
            dateFilter: filter,
            cellSizeMeters: resolution.cellSizeMeters,
            minimumWorkoutCount: max(1, minimumWorkoutCount),
            maximumRenderedCellCount: PersonalHeatmapConfiguration.defaultMaximumRenderedCellCount
        )
    }

    private func startOfDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    private func endOfDay(_ date: Date) -> Date {
        // The day's own interval, not its start plus one day: a day whose
        // midnight daylight saving skips starts at 01:00, and one day later
        // is 01:00 on a day that starts at 00:00.
        calendar.dateInterval(of: .day, for: date)?.end.addingTimeInterval(-1) ?? date
    }

    /// Cache-key clock: relative presets stabilize within the hour. Absolute
    /// modes do not depend on the clock, so they use one stable sentinel.
    func cacheNow(for preset: PersonalHeatmapDatePreset, now: Date) -> Date {
        switch preset {
        case .allTime, .custom:
            return .distantPast
        case .last30Days, .last90Days, .currentYear:
            return calendar.dateInterval(of: .hour, for: now)?.start ?? now
        }
    }
}

/// A finished build and the runs it had to leave out.
nonisolated private struct HeatmapBuild: Sendable {
    let snapshot: PersonalHeatmapSnapshot
    var unreadableRunCount = 0
}

/// Workouts read together, with an empty one for each that could not be read.
nonisolated private struct HeatmapBatch: Sendable {
    var workouts: [RunWorkout] = []
    var unreadableRunCount = 0
    /// The error of the last workout that could not be read.
    var error: WorkoutLibraryError?
}

nonisolated private extension WorkoutLibraryError {
    /// Whether the data of one workout is missing or damaged. Any other error
    /// is about the library.
    var concernsOneWorkout: Bool {
        switch self {
        case .workoutMissing, .workoutCorrupted: true
        default: false
        }
    }
}
