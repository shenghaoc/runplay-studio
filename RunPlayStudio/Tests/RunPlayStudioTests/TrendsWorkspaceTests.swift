import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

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

    /// Awaits the trends build instead of polling its published state.
    private func waitForTrendsReady(_ viewModel: TrendsViewModel) async -> Bool {
        await viewModel.computeTask?.value
        switch viewModel.loadState {
        case .ready, .empty: return true
        case .failed: return false
        default: return false
        }
    }

    // MARK: - Chart axis

    /// A metric without values in the first and last periods still covers them,
    /// and no two marks fall in one period.
    @Test func testEveryChartCoversEveryPeriod() throws {
        let starts = (1...12).map { utcDate(2026, $0, 1, 0) }
        let points = (1...12).map { month in
            TrendsChartPoint(
                key: WorkoutTrendsPeriodKey(kind: .month, year: 2026, ordinal: month),
                periodStart: utcDate(2026, month, 1, 0),
                periodEnd: utcDate(2026, month + 1, 1, 0),
                label: "",
                value: (2...11).contains(month) ? 1 : nil,
                runCount: 0,
                contributingRuns: nil
            )
        }
        #expect(TrendsChartAxis.domain(of: points) == utcDate(2026, 1, 1, 0)...utcDate(2027, 1, 1, 0))
        #expect(TrendsChartAxis.domain(of: []) == .distantPast ... .distantFuture)
        #expect(TrendsChartAxis.marks(for: starts) == [1, 3, 5, 7, 9, 11].map { utcDate(2026, $0, 1, 0) })
        #expect(TrendsChartAxis.marks(for: Array(starts.prefix(3))) == Array(starts.prefix(3)))
    }

    /// The buckets are Gregorian years. With a Persian system calendar, the
    /// year that contains 1 January 2026 ends in March 2026.
    @Test func testTheAxisEndsWithTheLastBucketInANonGregorianCalendar() async throws {
        var persian = Calendar(identifier: .persian)
        persian.timeZone = utc
        let viewModel = TrendsViewModel(calendar: persian, timeZone: utc, announcementPolicy: .silent())
        viewModel.nowProvider = { self.utcDate(2026, 9, 14) }
        viewModel.period = .year
        viewModel.range = .allTime
        let workouts = [
            makeWorkout(name: "A", start: utcDate(2025, 5, 2)),
            makeWorkout(name: "B", start: utcDate(2026, 9, 10))
        ]
        viewModel.refresh(inputs: TrendsRefreshInputs(
            workouts: workouts.summaries,
            entries: workouts.map {
                WorkoutLibraryEntry.make(from: WorkoutSummary($0), libraryIndex: 0, isFavorite: false)
            },
            documents: [:],
            smartCollections: [],
            currentQuery: nil
        ))
        #expect(await waitForTrendsReady(viewModel))

        let points = viewModel.chartPoints(for: .distance)
        #expect(points.map(\.periodStart) == [utcDate(2025, 1, 1, 0), utcDate(2026, 1, 1, 0)])
        #expect(TrendsChartAxis.domain(of: points) == utcDate(2025, 1, 1, 0)...utcDate(2027, 1, 1, 0))

        // The marks are placed with the buckets' calendar, not with `persian`.
        let chartCalendar = viewModel.chartCalendar
        #expect(chartCalendar.identifier == .gregorian)
        #expect(chartCalendar.timeZone == utc)
        #expect(chartCalendar.firstWeekday == persian.firstWeekday)
        #expect(chartCalendar.minimumDaysInFirstWeek == persian.minimumDaysInFirstWeek)
        #expect(
            chartCalendar.dateInterval(of: .year, for: utcDate(2026, 1, 1, 0))?.end == utcDate(2027, 1, 1, 0)
        )
        #expect(persian.dateInterval(of: .year, for: utcDate(2026, 1, 1, 0))?.end != utcDate(2027, 1, 1, 0))
    }

    /// Whole numbers would label the marks at 20 and 20.5 the same.
    @Test(arguments: [TrendsMetric.distance, .heartRate, .ascent])
    func testValueMarksKeepTheDecimalsTheyNeed(metric: TrendsMetric) {
        let locale = Locale(identifier: "en_US")
        #expect([20, 20.5, 21].map { metric.axisLabel($0, locale: locale) } == ["20", "20.5", "21"])
        #expect(TrendsMetric.pace.axisLabel(330) == "5:30")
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

    @Test func testInitialTrendsLeavesTheSmartCollectionPreselectArmed() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "A", start: utcDate(2026, 9, 2))
        appState.showLibrary([workout])
        let collection = WorkoutSmartCollection(name: "Trail", query: WorkoutLibrarySavedQuery())
        appState.libraryOrganization.smartCollections = [collection]

        #expect(!appState.trends.hasBeenOpened)

        appState.navigation.showSmartCollection(id: collection.id)
        appState.navigation.showTrends()
        #expect(appState.trends.scope == .smartCollection(collection.id))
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

        // Await the query published for the filtered result.
        await appState.workoutLibrary.queryTask?.value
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
                WorkoutLibraryEntry.make(from: WorkoutSummary($0), libraryIndex: 0, isFavorite: false)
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
                WorkoutLibraryEntry.make(from: WorkoutSummary(tagged), libraryIndex: 0, isFavorite: false, tagIDs: [tagID], tagsByID: [tagID: tag]),
                WorkoutLibraryEntry.make(from: WorkoutSummary(untagged), libraryIndex: 1, isFavorite: false)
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
            entries: [WorkoutLibraryEntry.make(from: WorkoutSummary(workout), libraryIndex: 0, isFavorite: false)],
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
        let started: AsyncStream<Void>
        let cancelled: AsyncStream<Void>
        private let startedContinuation: AsyncStream<Void>.Continuation
        private let cancelledContinuation: AsyncStream<Void>.Continuation
        private(set) var didStart = false
        private(set) var sawCancellation = false

        init() {
            let startedPair = AsyncStream<Void>.makeStream()
            started = startedPair.stream
            startedContinuation = startedPair.continuation
            let cancelledPair = AsyncStream<Void>.makeStream()
            cancelled = cancelledPair.stream
            cancelledContinuation = cancelledPair.continuation
        }

        func recordStart() {
            didStart = true
            startedContinuation.yield()
        }

        func recordCancellation() {
            sawCancellation = true
            cancelledContinuation.yield()
        }
    }

    /// Query service that suspends until cancelled, and records whether
    /// cancellation actually reached it.
    private final class SlowQueryService: WorkoutLibraryQuerying {
        let recorder = CancellationRecorder()
        private let gate = TestCancellationGate()

        func execute(
            entries: [WorkoutLibraryEntry],
            documents: [UUID: WorkoutLibrarySearchDocument],
            query: WorkoutLibraryQuery
        ) async throws -> WorkoutLibraryQueryResult {
            await recorder.recordStart()
            do {
                try await gate.suspendUntilCancelled()
            } catch {
                await recorder.recordCancellation()
                throw error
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
            entries: [WorkoutLibraryEntry.make(from: WorkoutSummary(workout), libraryIndex: 0, isFavorite: false)],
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
        let startedStream = service.recorder.started
        var started = startedStream.makeAsyncIterator()
        _ = await started.next()
        #expect(await service.recorder.didStart)

        viewModel.cancel()

        // A detached task would run on regardless; a structured child task
        // carries the cancellation into the query.
        let cancelledStream = service.recorder.cancelled
        var cancelled = cancelledStream.makeAsyncIterator()
        _ = await cancelled.next()
        #expect(await service.recorder.sawCancellation)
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
            periodEnd: Date(timeIntervalSince1970: Double(ordinal + 1) * 86_400),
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


}
