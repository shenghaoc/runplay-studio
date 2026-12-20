import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@MainActor
@Suite struct TrendsWorkspaceTests {

    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeWorkout(
        name: String,
        id: UUID = UUID(),
        start: Date,
        distanceMeters: Double = 1_000,
        activeSeconds: Double = 300,
        heartRate: Double? = nil,
        ascent: Double? = nil
    ) -> RunWorkout {
        var summary = RunSummary(
            totalDistanceMeters: distanceMeters,
            totalElapsedSeconds: activeSeconds + 60,
            totalActiveSeconds: activeSeconds
        )
        summary.averageHeartRateBPM = heartRate
        if let ascent {
            summary.elevationGainMeters = ascent
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, activityType: "running", startDate: start),
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 1.3,
                    longitude: 103.8,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: start.addingTimeInterval(activeSeconds),
                    latitude: 1.31,
                    longitude: 103.9,
                    distanceFromStartMeters: distanceMeters,
                    elapsedSeconds: activeSeconds
                )
            ],
            summary: summary
        )
    }

    private func utcDate(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour
        ))!
    }

    /// Polls until the async trends build publishes, bounded in time.
    private func waitForTrendsReady(_ viewModel: TrendsViewModel, timeout: TimeInterval = 2) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if case .ready = viewModel.loadState { return true }
            if case .empty = viewModel.loadState { return true }
            if case .failed = viewModel.loadState { return false }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    // MARK: - Workspace transitions

    @Test func testEnteringTrendsSetsWorkspaceModeAndKeepsSelection() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        appState.selectWorkout(workout)

        appState.navigation.showTrends()

        #expect(appState.workspaceMode == .trends)
        #expect(appState.selectedWorkout?.id == workout.id)
        #expect(appState.navigation.sidebarSelection == .trends)
    }

    @Test func testSelectingWorkoutExitsTrends() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        let b = makeWorkout(name: "B", start: utcDate(2026, 8, 2))
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showTrends()

        appState.selectWorkout(b)

        #expect(appState.workspaceMode == .workout)
    }

    @Test func testEnteringComparisonAndAllRunsExitTrends() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        let b = makeWorkout(name: "B", start: utcDate(2026, 8, 2))
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showTrends()

        appState.comparisonViewModel.setComparison(b)
        #expect(appState.workspaceMode == .comparison)

        appState.navigation.showTrends()
        appState.navigation.showWorkoutLibrary()
        #expect(appState.workspaceMode == .workoutLibrary)
    }

    @Test func testShowTrendsPreselectsActiveSmartCollectionScope() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "Trail", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]
        appState.navigation.showSmartCollection(id: collection.id)

        appState.navigation.showTrends()

        #expect(appState.trends.scope == .smartCollection(collection.id))

        // An explicit user selection is never overwritten on re-entry.
        appState.trends.scope = .entireLibrary
        appState.navigation.showWorkoutLibrary(restoreManualQuery: true)
        appState.navigation.showSmartCollection(id: collection.id)
        appState.navigation.showTrends()
        #expect(appState.trends.scope == .entireLibrary)
    }

    @Test func testDefaultSessionLeavesTheSmartCollectionPreselectArmed() {
        // Startup restores a synthesized default session when no file exists.
        // That must not count as the user having opened Trends, or the
        // preselect is dead on every launch.
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "Trail", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]

        appState.trends.restoreSessionState(AppSessionTrendsState())
        #expect(!appState.trends.hasBeenOpened)

        appState.navigation.showSmartCollection(id: collection.id)
        appState.navigation.showTrends()
        #expect(appState.trends.scope == .smartCollection(collection.id))
    }

    @Test func testPersistedSessionSuppressesTheSmartCollectionPreselect() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "Trail", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]

        // A session carrying a real selection is an explicit user choice.
        appState.trends.restoreSessionState(
            AppSessionTrendsState(periodRaw: "week", rangeRaw: "allTime")
        )
        #expect(appState.trends.hasBeenOpened)

        appState.navigation.showSmartCollection(id: collection.id)
        appState.navigation.showTrends()
        #expect(appState.trends.scope == .entireLibrary)
    }

    @Test func testPeriodNavigationFiltersAllRuns() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let inPeriod = makeWorkout(name: "Sep", start: utcDate(2026, 9, 2))
        let outOfPeriod = makeWorkout(name: "Jul", start: utcDate(2026, 7, 2))
        appState.showLibrary([inPeriod, outOfPeriod])
        appState.selectWorkout(inPeriod)
        appState.navigation.showTrends()

        let key = WorkoutTrendsPeriodKey(kind: .month, year: 2026, ordinal: 9)
        appState.navigation.showWorkoutsInTrendsPeriod(key)

        #expect(appState.workspaceMode == .workoutLibrary)
        let expectedBounds = WorkoutTrendsAggregator.periodBounds(for: key, timeZone: .current)
        #expect(
            appState.workoutLibrary.dateFilter == .custom(start: expectedBounds.start, end: expectedBounds.end.addingTimeInterval(-1))
        )
        #expect(appState.workoutLibrary.customDateStart == expectedBounds.start)

        // The filtered result publishes asynchronously; poll bounded in time.
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline,
              !appState.workoutLibrary.resultIDs.contains(inPeriod.id) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(appState.workoutLibrary.resultIDs.contains(inPeriod.id))
        #expect(!appState.workoutLibrary.resultIDs.contains(outOfPeriod.id))
    }

    @Test func testPeriodNavigationOverCollectionMarksModified() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "All the runs", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]
        appState.navigation.showSmartCollection(id: collection.id)

        appState.navigation.showWorkoutsInTrendsPeriod(
            WorkoutTrendsPeriodKey(kind: .year, year: 2026, ordinal: 1)
        )

        #expect(appState.workoutLibrary.queryContext == .smartCollection(id: collection.id, isModified: true))
    }

    // MARK: - View model

    @Test func testViewModelAggregatesAndDisclosesContributors() async throws {
        let viewModel = TrendsViewModel(
            calendar: Calendar(identifier: .iso8601),
            timeZone: utc,
            announcementPolicy: .silent()
        )
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        let workouts = [
            makeWorkout(name: "A", start: utcDate(2026, 9, 2), distanceMeters: 10_000, activeSeconds: 3_600, heartRate: 150, ascent: 200),
            makeWorkout(name: "B", start: utcDate(2026, 9, 10), distanceMeters: 5_000, activeSeconds: 1_200)
        ]
        viewModel.period = .month
        viewModel.range = .allTime

        viewModel.refresh(inputs: TrendsRefreshInputs(
            workouts: workouts.summaries,
            entries: workouts.map {
                WorkoutLibraryEntry.make(from: WorkoutSummary($0), manifestIndex: 0, isFavorite: false)
            },
            documents: [:],
            smartCollections: [],
            currentQuery: nil
        ))

        let ready = await waitForTrendsReady(viewModel)
        #expect(ready)
        #expect(viewModel.aggregation?.buckets.count == 1)
        #expect(viewModel.aggregation?.includedRunCount == 2)
        #expect(viewModel.aggregation?.heartRateContributingRuns == 1)
        let spoken = viewModel.accessibilitySummary()?.spokenSummary
        #expect(spoken?.contains("1 of 2 runs") == true)
    }

    @Test func testViewModelSmartCollectionScopeFiltersRows() async throws {
        let viewModel = TrendsViewModel(
            calendar: Calendar(identifier: .iso8601),
            timeZone: utc,
            announcementPolicy: .silent()
        )
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        viewModel.range = .allTime
        let tagged = makeWorkout(name: "Tagged", start: utcDate(2026, 9, 2))
        let untagged = makeWorkout(name: "Untagged", start: utcDate(2026, 9, 3))
        let workouts = [tagged, untagged]
        let tagID = UUID()
        let tag = WorkoutTag(id: tagID, name: "Trail")
        let collection = WorkoutSmartCollection(
            name: "Trail",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [tagID], match: .any))
            )
        )
        viewModel.scope = .smartCollection(collection.id)

        viewModel.refresh(inputs: TrendsRefreshInputs(
            workouts: workouts.summaries,
            entries: [
                WorkoutLibraryEntry.make(from: WorkoutSummary(tagged), manifestIndex: 0, isFavorite: false, tagIDs: [tagID], tagsByID: [tagID: tag]),
                WorkoutLibraryEntry.make(from: WorkoutSummary(untagged), manifestIndex: 1, isFavorite: false)
            ],
            documents: [:],
            smartCollections: [collection],
            currentQuery: nil
        ))

        let ready = await waitForTrendsReady(viewModel)
        #expect(ready)
        #expect(viewModel.aggregation?.includedRunCount == 1)
        #expect(abs((viewModel.aggregation?.totalDistanceMeters ?? 0) - 1_000) <= 1e-9)
    }

    @Test func testViewModelEmptyLibraryShowsEmptyState() async throws {
        let viewModel = TrendsViewModel(timeZone: utc, announcementPolicy: .silent())
        viewModel.refresh(inputs: .empty)
        let settled = await waitForTrendsReady(viewModel)
        #expect(settled)
        #expect(viewModel.loadState == .empty(.noWorkouts))
    }

    // MARK: - Session persistence

    @Test func testSessionRoundTripRestoresTrendsDestinationAndFilters() async throws {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        appState.selectWorkout(workout)
        let collection = WorkoutSmartCollection(name: "Trail", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]
        appState.navigation.showTrends()
        appState.trends.period = .week
        appState.trends.range = .last6Months
        appState.trends.scope = .smartCollection(collection.id)

        let snapshot = appState.makeSessionSnapshot()
        #expect(snapshot.destination == .trends)
        #expect(snapshot.trends.periodRaw == "week")
        #expect(snapshot.trends.rangeRaw == "last6Months")
        #expect(snapshot.trends.scopeKindRaw == "smartCollection")
        #expect(snapshot.trends.scopeSmartCollectionID == collection.id)

        // Apply to a fresh state mimicking relaunch restore.
        let restored = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        restored.showLibrary([workout])
        restored.selectWorkout(workout)
        restored.libraryOrganization.smartCollections = [collection]
        await restored.applySessionSnapshot(snapshot)
        #expect(restored.workspaceMode == .trends)
        #expect(restored.trends.period == .week)
        #expect(restored.trends.range == .last6Months)
        #expect(restored.trends.scope == .smartCollection(collection.id))
    }


    @Test func testValidatorRepairsInvalidTrendsState() {
        let context = AppSessionValidationContext(smartCollectionIDs: [])
        let snapshot = AppSessionSnapshot(
            destination: .trends,
            trends: AppSessionTrendsState(
                periodRaw: "decade",
                rangeRaw: "forever",
                scopeKindRaw: "smartCollection",
                scopeSmartCollectionID: UUID()
            )
        )
        let result = AppSessionValidator.validate(snapshot, context: context)
        #expect(result.usedFallback)
        #expect(result.snapshot.trends.periodRaw == "month")
        #expect(result.snapshot.trends.rangeRaw == "last12Months")
        #expect(result.snapshot.trends.scopeKindRaw == "entireLibrary")
        #expect(result.snapshot.trends.scopeSmartCollectionID == nil)
    }

    // MARK: - Empty-state caching and cancellation

    @Test func testCachedResultRestoresScopeExcludedEmptyState() async throws {
        let viewModel = TrendsViewModel(
            calendar: Calendar(identifier: .iso8601),
            timeZone: utc,
            announcementPolicy: .silent()
        )
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        viewModel.range = .allTime
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        let collection = WorkoutSmartCollection(
            name: "Nothing",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [UUID()], match: .any))
            )
        )
        viewModel.scope = .smartCollection(collection.id)
        let inputs = TrendsRefreshInputs(
            workouts: [workout].summaries,
            entries: [WorkoutLibraryEntry.make(from: WorkoutSummary(workout), manifestIndex: 0, isFavorite: false)],
            documents: [:],
            smartCollections: [collection],
            currentQuery: nil
        )

        viewModel.refresh(inputs: inputs)
        let first = await waitForTrendsReady(viewModel)
        #expect(first)
        #expect(viewModel.loadState == .empty(.scopeExcludedAll))

        // Switch period and back: the second pass is served from the cache and
        // must restore the same explanation, not a bare "ready" blank chart.
        viewModel.period = .week
        viewModel.refresh(inputs: inputs)
        let second = await waitForTrendsReady(viewModel)
        #expect(second)
        viewModel.period = .month
        viewModel.refresh(inputs: inputs)
        #expect(viewModel.loadState == .empty(.scopeExcludedAll))
    }

    private actor CancellationRecorder {
        private(set) var didStart = false
        private(set) var sawCancellation = false
        func recordStart() { didStart = true }
        func record() { sawCancellation = true }
    }

    /// Query service that blocks long enough to be cancelled, and records
    /// whether cancellation actually reached it.
    private final class SlowQueryService: WorkoutLibraryQuerying {
        let recorder = CancellationRecorder()

        func execute(
            entries: [WorkoutLibraryEntry],
            documents: [UUID: WorkoutLibrarySearchDocument],
            query: WorkoutLibraryQuery
        ) async throws -> WorkoutLibraryQueryResult {
            await recorder.recordStart()
            for _ in 0..<200 {
                if Task.isCancelled {
                    await recorder.record()
                    throw CancellationError()
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return WorkoutLibraryQueryResult(
                matchingIDs: entries.map(\.id),
                totalCount: entries.count,
                filteredCount: entries.count,
                query: query
            )
        }
    }

    @Test func testCancelReachesTheAggregationWork() async throws {
        let service = SlowQueryService()
        let viewModel = TrendsViewModel(
            queryService: service,
            calendar: Calendar(identifier: .iso8601),
            timeZone: utc,
            announcementPolicy: .silent()
        )
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        viewModel.scope = .currentLibraryFilter
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))

        viewModel.refresh(inputs: TrendsRefreshInputs(
            workouts: [workout].summaries,
            entries: [WorkoutLibraryEntry.make(from: WorkoutSummary(workout), manifestIndex: 0, isFavorite: false)],
            documents: [:],
            smartCollections: [],
            currentQuery: WorkoutLibraryQuery(
                searchText: "",
                filter: WorkoutLibraryFilter(),
                sort: .dateNewest,
                now: utcDate(2026, 9, 14),
                calendar: Calendar(identifier: .iso8601)
            )
        ))
        #expect(viewModel.isComputing)

        // Let the query actually start, so cancellation has to travel into
        // in-flight work rather than being caught at the first checkpoint.
        let startDeadline = Date().addingTimeInterval(2)
        var didStart = await service.recorder.didStart
        while Date() < startDeadline, !didStart {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
            didStart = await service.recorder.didStart
        }
        #expect(didStart)

        viewModel.cancel()

        // A detached task would run on regardless; a structured child task
        // carries the cancellation into the query.
        let deadline = Date().addingTimeInterval(2)
        var sawCancellation = await service.recorder.sawCancellation
        while Date() < deadline, !sawCancellation {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
            sawCancellation = await service.recorder.sawCancellation
        }
        #expect(sawCancellation)
        #expect(!viewModel.isComputing)
    }

    @Test func testContainsPeriodTracksTheAppliedWindow() async throws {
        let viewModel = TrendsViewModel(
            calendar: Calendar(identifier: .iso8601),
            timeZone: utc,
            announcementPolicy: .silent()
        )
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        viewModel.range = .allTime
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        viewModel.refresh(inputs: TrendsRefreshInputs(
            workouts: [workout].summaries,
            entries: [],
            documents: [:],
            smartCollections: [],
            currentQuery: nil
        ))
        let ready = await waitForTrendsReady(viewModel)
        #expect(ready)

        #expect(viewModel.containsPeriod(
            WorkoutTrendsPeriodKey(kind: .month, year: 2026, ordinal: 9)
        ))
        // A period the window never covered: the inspector must not hold a
        // selection for it.
        #expect(!viewModel.containsPeriod(
            WorkoutTrendsPeriodKey(kind: .month, year: 2019, ordinal: 3)
        ))
    }

    // MARK: - Chart gap splitting

    private func chartPoint(_ ordinal: Int, _ value: Double?) -> TrendsChartPoint {
        let key = WorkoutTrendsPeriodKey(kind: .month, year: 2026, ordinal: ordinal)
        return TrendsChartPoint(
            key: key,
            periodStart: Date(timeIntervalSince1970: Double(ordinal) * 86_400),
            label: "M\(ordinal)",
            value: value,
            runCount: value == nil ? 0 : 1,
            contributingRuns: nil
        )
    }

    @Test func testGapSplitSeriesBreaksAtValuelessPeriods() {
        // Jan and Mar carry a value, Feb does not: two series, never one line
        // drawn straight across the gap.
        let series = TrendsChartPoint.gapSplitSeries([
            chartPoint(1, 5),
            chartPoint(2, nil),
            chartPoint(3, 7)
        ])
        #expect(series.count == 2)
        #expect(series.first?.map(\.value) == [5])
        #expect(series.last?.map(\.value) == [7])
    }

    @Test func testGapSplitSeriesHandlesLeadingTrailingAndEmptyInput() {
        #expect(TrendsChartPoint.gapSplitSeries([]).isEmpty)
        #expect(TrendsChartPoint.gapSplitSeries([chartPoint(1, nil)]).isEmpty)

        let edges = TrendsChartPoint.gapSplitSeries([
            chartPoint(1, nil),
            chartPoint(2, 6),
            chartPoint(3, 7),
            chartPoint(4, nil)
        ])
        #expect(edges.count == 1)
        #expect(edges.first?.map(\.value) == [6, 7])
    }


    @Test func testUnknownTrendsDestinationKindFallsBackToWorkout() throws {
        let json = Data(#"{"kind":"spaceStation"}"#.utf8)
        let destination = try JSONDecoder().decode(AppSessionDestination.self, from: json)
        #expect(destination == .workout)
    }
}
