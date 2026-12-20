import Foundation
import Synchronization
import RunPlayCore
import Testing
@testable import RunPlayStudio

// MARK: - Controllable fake builder

private nonisolated final class ControllableHeatmapBuilder: PersonalHeatmapBuilding, Sendable {
    private struct State {
        var shouldWait = false
        var error: Error?
        var snapshot: PersonalHeatmapSnapshot?
        var buildCount = 0
        var cancellationCount = 0
        var continueContinuation: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    var buildCount: Int {
        state.withLock { $0.buildCount }
    }

    var cancellationCount: Int {
        state.withLock { $0.cancellationCount }
    }

    func setShouldWait(_ value: Bool) {
        state.withLock { $0.shouldWait = value }
    }

    func setError(_ error: Error?) {
        state.withLock { $0.error = error }
    }

    func setSnapshot(_ snapshot: PersonalHeatmapSnapshot?) {
        state.withLock { $0.snapshot = snapshot }
    }

    func resumeWaitingBuild() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            let continuation = state.continueContinuation
            state.continueContinuation = nil
            return continuation
        }
        continuation?.resume()
    }

    func build(
        routes: PersonalHeatmapRoutes,
        configuration: PersonalHeatmapConfiguration,
        isCancelled: @Sendable () -> Bool
    ) throws -> PersonalHeatmapSnapshot {
        let input = state.withLock { state in
            state.buildCount += 1
            return (state.shouldWait, state.error, state.snapshot)
        }

        if input.0 {
            while true {
                if isCancelled() {
                    recordCancellation()
                    throw CancellationError()
                }
                if !state.withLock({ $0.shouldWait }) { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            if isCancelled() {
                recordCancellation()
                throw CancellationError()
            }
        }

        if isCancelled() {
            recordCancellation()
            throw CancellationError()
        }
        if let error = input.1 { throw error }
        if let snapshot = input.2 { return snapshot }

        // Default: empty or simple snapshot based on the workouts with points.
        let withRoute = routes.appendedCount
        if withRoute == 0 {
            return .empty(configuration: configuration)
        }
        let cellID = PersonalHeatmapCellID(x: 0, y: 0)
        let bounds = PersonalHeatmapCellBounds(
            minLatitude: 1.3, maxLatitude: 1.301,
            minLongitude: 103.8, maxLongitude: 103.801
        )
        return PersonalHeatmapSnapshot(
            cells: [
                PersonalHeatmapCell(
                    id: cellID,
                    workoutCount: withRoute,
                    normalizedIntensity: 1,
                    bounds: bounds
                )
            ],
            statistics: PersonalHeatmapStatistics(
                includedWorkoutCount: withRoute,
                totalDistanceMeters: 0,
                maximumOverlap: withRoute,
                requestedCellSizeMeters: configuration.cellSizeMeters,
                effectiveCellSizeMeters: configuration.cellSizeMeters,
                resolutionWasAdjusted: false,
                excludedUndatedWorkoutCount: 0,
                excludedNoRouteWorkoutCount: routes.candidateCount - withRoute
            ),
            diagnostics: .empty,
            configuration: configuration,
            bounds: PersonalHeatmapBounds(
                minLatitude: bounds.minLatitude,
                maxLatitude: bounds.maxLatitude,
                minLongitude: bounds.minLongitude,
                maxLongitude: bounds.maxLongitude
            )
        )
    }

    private func recordCancellation() {
        state.withLock { $0.cancellationCount += 1 }
    }
}

@Suite struct PersonalHeatmapViewModelTests {

    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
    private let details = WorkoutDetailLoader(store: nil)

    /// Summaries of workouts whose routes the view model can load.
    private func kept(_ workouts: [RunWorkout]) -> [WorkoutSummary] {
        details.keepUnsaved(workouts)
        return workouts.summaries
    }

    private func makeWorkout(name: String, hasRoute: Bool = true, startDate: Date? = nil) -> RunWorkout {
        let startDate = startDate ?? fixedNow
        let points: [RoutePoint]
        if hasRoute {
            points = [
                RoutePoint(
                    timestamp: startDate,
                    latitude: 1.3,
                    longitude: 103.8,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: startDate.addingTimeInterval(60),
                    latitude: 1.301,
                    longitude: 103.801,
                    distanceFromStartMeters: 100,
                    elapsedSeconds: 60
                )
            ]
        } else {
            points = []
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: startDate),
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: hasRoute ? 100 : 0, totalElapsedSeconds: 60)
        )
    }

    /// A wall-clock time at a fixed UTC offset, for exact instants around
    /// daylight-saving transitions.
    private func instant(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int, _ minute: Int = 0, _ second: Int = 0,
        utcOffsetHours: Int
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: utcOffsetHours * 3_600)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        ))!
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool,
        timeout: TimeInterval = 2.0,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("Condition not met within \(timeout)s", sourceLocation: sourceLocation)
    }

    @Test func testSuccessfulResult() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }

        let workouts = [makeWorkout(name: "A"), makeWorkout(name: "B")]
        vm.refresh(workouts: kept(workouts))

        await waitUntil { vm.loadState == .ready && vm.snapshot != nil }
        #expect(vm.snapshot?.statistics.includedWorkoutCount == 2)
        #expect(!vm.mapAreas.isEmpty)
        #expect(!vm.isComputing)
    }

    @Test func testStaleRequestDoesNotOverwriteNewerResult() async {
        let builder = ControllableHeatmapBuilder()
        builder.setShouldWait(true)
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }

        let first = [makeWorkout(name: "A")]
        vm.refresh(workouts: kept(first))
        // The first build is in flight and held by the builder.
        await waitUntil { builder.buildCount == 1 && vm.isComputing }

        // A newer request for a different key supersedes it.
        vm.minimumWorkoutCount = 2
        let second = [makeWorkout(name: "A"), makeWorkout(name: "B")]
        vm.refresh(workouts: kept(second))
        builder.setShouldWait(false)

        await waitUntil { !vm.isComputing && vm.snapshot != nil }
        // The fake counts the workouts it was given: 2 for the newer request,
        // 1 for the superseded one.
        #expect(vm.snapshot?.statistics.includedWorkoutCount == 2)
        #expect(vm.loadState == .ready)
        #expect(builder.buildCount == 2)
        // The superseded build was told to stop.
        await waitUntil { builder.cancellationCount == 1 }
    }

    @Test func testAbsoluteDatePresetsIgnoreWallClockForCacheKeys() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        var currentNow = fixedNow
        vm.nowProvider = { currentNow }
        let workouts = [makeWorkout(name: "A")]

        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }
        let allTimeBuildCount = builder.buildCount

        currentNow = currentNow.addingTimeInterval(3_600)
        vm.refresh(workouts: kept(workouts))
        #expect(builder.buildCount == allTimeBuildCount)
        // A changed key would start loading at once; the build itself is async.
        #expect(!vm.isComputing)
        #expect(vm.loadState == .ready)

        vm.datePreset = .custom
        vm.customStartDate = fixedNow.addingTimeInterval(-86_400)
        vm.customEndDate = fixedNow
        vm.refresh(workouts: kept(workouts))
        await waitUntil { builder.buildCount == allTimeBuildCount + 1 && !vm.isComputing }
        let customBuildCount = builder.buildCount

        currentNow = currentNow.addingTimeInterval(3_600)
        vm.refresh(workouts: kept(workouts))
        #expect(builder.buildCount == customBuildCount)
        #expect(!vm.isComputing)
        #expect(vm.loadState == .ready)
    }

    @Test func testCacheHitCancelsSupersededBuild() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]

        // Populate the All Time cache first.
        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }
        let cachedBuildCount = builder.buildCount

        // Start an uncached relative-filter build, then switch back to the
        // cached result before the first build can complete.
        builder.setShouldWait(true)
        vm.datePreset = .last30Days
        vm.refresh(workouts: kept(workouts))
        await waitUntil { builder.buildCount == cachedBuildCount + 1 && vm.isComputing }

        vm.datePreset = .allTime
        vm.refresh(workouts: kept(workouts))

        await waitUntil { builder.cancellationCount == 1 }
        #expect(vm.loadState == .ready)
        #expect(!vm.isComputing)
        builder.setShouldWait(false)
    }

    @Test func testSupersededCleanupLeavesTheNewerBuildCancellable() async {
        let builder = ControllableHeatmapBuilder()
        builder.setShouldWait(true)
        defer { builder.setShouldWait(false) }
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]

        vm.refresh(workouts: kept(workouts))
        await waitUntil { builder.buildCount == 1 }
        vm.minimumWorkoutCount = 2
        vm.refresh(workouts: kept(workouts))
        await waitUntil { builder.buildCount == 2 && builder.cancellationCount == 1 }
        // Let the first request finish its cleanup before the second is cancelled.
        for _ in 0..<100 { await Task.yield() }

        vm.cancel()
        await waitUntil { builder.cancellationCount == 2 }
    }

    @Test func testLibraryChangeInvalidatesCache() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }

        let a = makeWorkout(name: "A")
        vm.refresh(workouts: kept([a]))
        await waitUntil { vm.loadState == .ready }
        let countAfterFirst = builder.buildCount

        let b = makeWorkout(name: "B")
        vm.refresh(workouts: kept([a, b]))
        await waitUntil { builder.buildCount > countAfterFirst }
        #expect(vm.snapshot?.statistics.includedWorkoutCount == 2)
    }

    @Test func testCancelStopsLoadingWithoutPublishingFailure() async {
        let builder = ControllableHeatmapBuilder()
        builder.setShouldWait(true)
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }

        vm.refresh(workouts: kept([makeWorkout(name: "A")]))
        await waitUntil { vm.isComputing }
        vm.cancel()
        #expect(!vm.isComputing)
        if case .failed = vm.loadState {
            Issue.record("cancel should not publish failure")
        }
        builder.setShouldWait(false)
    }

    // MARK: - Duplicate-request coalescing

    @Test func testRepeatedRefreshForSettledKeyDoesNotRebuild() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]

        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }
        #expect(builder.buildCount == 1)

        // The workspace view refreshes from `onChange` as well as from the
        // control that made the change; neither should restart settled work.
        vm.refresh(workouts: kept(workouts))
        vm.refresh(workouts: kept(workouts))
        #expect(builder.buildCount == 1)
        #expect(vm.loadState == .ready)
    }

    @Test func testRepeatedRefreshForEmptyResultAnnouncesOnce() async {
        let builder = ControllableHeatmapBuilder()
        let recorder = RecordingAccessibilityAnnouncer()
        let vm = PersonalHeatmapViewModel(workoutDetails: details,
            builder: builder,
            now: fixedNow,
            announcementPolicy: AccessibilityAnnouncementPolicy(announcer: recorder)
        )
        vm.nowProvider = { self.fixedNow }

        vm.refresh(workouts: kept([]))
        await waitUntil { vm.loadState == .empty(.noGPSWorkouts) }
        #expect(builder.buildCount == 1)

        // Each duplicate used to take the cache-hit path and re-announce
        // "0 runs", because only `.ready` counted as settled.
        vm.refresh(workouts: kept([]))
        vm.refresh(workouts: kept([]))
        vm.refresh(workouts: kept([]))

        #expect(builder.buildCount == 1)
        #expect(vm.loadState == .empty(.noGPSWorkouts))
        #expect(recorder.messages == ["Heatmap ready. 0 runs included."])
    }

    @Test func testRefreshAfterFailedRetryRebuilds() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]

        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }

        // The failed retry leaves the old snapshot and fit in place for the
        // same key; that must not make the failure look settled.
        builder.setError(PersonalHeatmapError.invalidConfiguration)
        vm.retry(workouts: kept(workouts))
        await waitUntil {
            if case .failed = vm.loadState { return true }
            return false
        }

        builder.setError(nil)
        vm.refresh(workouts: kept(workouts))
        await waitUntil { builder.buildCount == 3 }
        await waitUntil { vm.loadState == .ready }
    }

    @Test func testBulkFilterChangeBuildsOnce() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]
        vm.datePreset = .last30Days
        vm.resolution = .fine
        vm.minimumWorkoutCount = 5

        // `resetFilters` refreshes, and the view then delivers one `onChange`
        // per mutated filter — four requests for one user action.
        vm.resetFilters(workouts: kept(workouts))
        #expect(vm.datePreset == .allTime)
        #expect(vm.resolution == .standard)
        #expect(vm.minimumWorkoutCount == 1)
        vm.refresh(workouts: kept(workouts))
        vm.refresh(workouts: kept(workouts))
        vm.refresh(workouts: kept(workouts))

        await waitUntil { vm.loadState == .ready }
        #expect(builder.buildCount == 1)
        #expect(builder.cancellationCount == 0)
    }

    @Test func testReentryAfterCancelRefits() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]

        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }
        let fitsAfterFirst = vm.fitRequest

        // Leaving and re-entering recreates the map surface, so the unchanged
        // key must still re-fit rather than be coalesced away.
        vm.cancel()
        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.fitRequest > fitsAfterFirst }
    }

    // MARK: - Custom range

    @Test func testCustomRangePickerBoundsPreventInversion() {
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: ControllableHeatmapBuilder(), now: fixedNow, announcementPolicy: .silent())
        vm.customStartDate = fixedNow.addingTimeInterval(-86_400 * 10)
        vm.customEndDate = fixedNow

        #expect(vm.customStartRange.upperBound == vm.customEndDate)
        #expect(vm.customEndRange.lowerBound == vm.customStartDate)
    }

    @Test func testInvertedCustomRangeSharesKeyWithOrderedRange() async {
        let builder = ControllableHeatmapBuilder()
        let vm = PersonalHeatmapViewModel(workoutDetails: details, builder: builder, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        let workouts = [makeWorkout(name: "A")]
        let early = fixedNow.addingTimeInterval(-86_400 * 10)

        vm.datePreset = .custom
        vm.customStartDate = fixedNow
        vm.customEndDate = early
        vm.refresh(workouts: kept(workouts))
        await waitUntil { vm.loadState == .ready }
        #expect(builder.buildCount == 1)

        // `makeConfiguration` orders the pair, so the ordered range is the same
        // filter and must not build a second time.
        vm.customStartDate = early
        vm.customEndDate = fixedNow
        vm.refresh(workouts: kept(workouts))
        #expect(builder.buildCount == 1)
        // A different key would start loading at once; the build itself is
        // async, so the count alone cannot show it.
        #expect(!vm.isComputing)
        #expect(vm.loadState == .ready)
    }

    // MARK: - Custom range across daylight saving

    @Test func testCustomRangeEndsAtLastSecondOfDayWhoseMidnightIsSkipped() async throws {
        // Chile skips midnight into Sunday 6 September 2026: that day starts
        // at 01:00 -03:00 and 7 September at 00:00 -03:00. The day's start
        // plus one day, less a second, would end the range at 00:59:59 on
        // 7 September and take in a run at 00:30 that morning.
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let lateOnEndDay = makeWorkout(name: "Late", startDate: instant(2026, 9, 6, 23, 30, utcOffsetHours: -3))
        let earlyNextDay = makeWorkout(name: "Early", startDate: instant(2026, 9, 7, 0, 30, utcOffsetHours: -3))

        let snapshot = try await buildOneDayCustomRange(
            on: instant(2026, 9, 6, 12, utcOffsetHours: -3),
            calendar: santiago,
            workouts: [lateOnEndDay, earlyNextDay]
        )

        #expect(
            snapshot.configuration.dateFilter == .range(
                start: instant(2026, 9, 6, 1, utcOffsetHours: -3),
                end: instant(2026, 9, 6, 23, 59, 59, utcOffsetHours: -3)
            )
        )
        #expect(snapshot.statistics.includedWorkoutCount == 1)
    }

    @Test func testCustomRangeEndsAtLastSecondOfTwentyFiveHourDay() async throws {
        // Control: New York repeats 01:00-02:00 on 1 November 2026, so that
        // day runs 25 hours, from 00:00 -04:00 to 00:00 -05:00.
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let lateOnEndDay = makeWorkout(name: "Late", startDate: instant(2026, 11, 1, 23, 30, utcOffsetHours: -5))
        let earlyNextDay = makeWorkout(name: "Early", startDate: instant(2026, 11, 2, 0, 30, utcOffsetHours: -5))

        let snapshot = try await buildOneDayCustomRange(
            on: instant(2026, 11, 1, 12, utcOffsetHours: -5),
            calendar: newYork,
            workouts: [lateOnEndDay, earlyNextDay]
        )

        #expect(
            snapshot.configuration.dateFilter == .range(
                start: instant(2026, 11, 1, 0, utcOffsetHours: -4),
                end: instant(2026, 11, 1, 23, 59, 59, utcOffsetHours: -5)
            )
        )
        #expect(snapshot.statistics.includedWorkoutCount == 1)
    }

    /// Picks `day` for both ends of a custom range and builds it with the
    /// production builder, whose snapshot carries the configured date filter
    /// and counts only the runs that filter admits.
    private func buildOneDayCustomRange(
        on day: Date,
        calendar: Calendar,
        workouts: [RunWorkout]
    ) async throws -> PersonalHeatmapSnapshot {
        let vm = PersonalHeatmapViewModel(workoutDetails: details, calendar: calendar, now: fixedNow, announcementPolicy: .silent())
        vm.nowProvider = { self.fixedNow }
        vm.datePreset = .custom
        vm.customStartDate = day
        vm.customEndDate = day
        vm.refresh(workouts: kept(workouts))
        await waitUntil { !vm.isComputing && vm.snapshot != nil }
        return try #require(vm.snapshot)
    }

    // MARK: - Workout revision

    @Test func testWorkoutRevisionTracksRouteContent() {
        let withRoute = makeWorkout(name: "A")
        let withoutRoute = makeWorkout(name: "A", hasRoute: false)

        #expect(
            PersonalHeatmapRequestKey.WorkoutRevision(WorkoutSummary(withRoute)) == PersonalHeatmapRequestKey.WorkoutRevision(WorkoutSummary(withRoute))
        )
        #expect(
            PersonalHeatmapRequestKey.WorkoutRevision(WorkoutSummary(withRoute)) != PersonalHeatmapRequestKey.WorkoutRevision(WorkoutSummary(withoutRoute))
        )
    }

}
