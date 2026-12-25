import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite struct WorkoutLibraryQueryTests {

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private let now = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC

    // MARK: - Helpers

    private func makeEntry(
        id: UUID = UUID(),
        index: Int = 0,
        favorite: Bool = false,
        name: String? = "Run",
        notes: String? = nil,
        displayName: String? = nil,
        activityType: String = "running",
        device: String? = nil,
        source: WorkoutSource = .gpx,
        provider: WorkoutImportProvider? = nil,
        filename: String? = nil,
        start: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        distance: Double = 5_000,
        pace: Double = 300,
        elapsed: Double = 1_800,
        hasHR: Bool = false,
        hasElev: Bool = false,
        hasLaps: Bool = false
    ) -> WorkoutLibraryEntry {
        let resolvedDisplay = displayName ?? name ?? "Untitled Run"
        return WorkoutLibraryEntry(
            id: id,
            libraryIndex: index,
            isFavorite: favorite,
            displayName: resolvedDisplay,
            metadataName: name,
            notes: notes,
            activityType: activityType,
            deviceName: device,
            source: source,
            importProvider: provider,
            originalFilename: filename,
            startDate: start,
            totalDistanceMeters: distance,
            activePaceSecondsPerKilometer: pace,
            totalElapsedSeconds: elapsed,
            hasHeartRate: hasHR,
            hasCorrectedElevation: hasElev,
            hasRecordedLaps: hasLaps,
            nameNotesRevision: "\(name ?? "")|\(notes ?? "")"
        )
    }

    private func query(
        text: String = "",
        filter: WorkoutLibraryFilter = .default,
        sort: WorkoutLibrarySort = .libraryOrder
    ) -> WorkoutLibraryQuery {
        WorkoutLibraryQuery(
            searchText: text,
            filter: filter,
            sort: sort,
            now: now,
            calendar: calendar
        )
    }

    private func run(
        _ entries: [WorkoutLibraryEntry],
        query: WorkoutLibraryQuery
    ) async throws -> WorkoutLibraryQueryResult {
        let docs = Dictionary(uniqueKeysWithValues: entries.map {
            ($0.id, WorkoutLibrarySearchDocument.make(from: $0, calendar: calendar))
        })
        return try await WorkoutLibraryQueryService().execute(
            entries: entries,
            documents: docs,
            query: query
        )
    }

    /// A wall-clock time at a fixed UTC offset, for exact instants around
    /// daylight-saving transitions.
    private func instant(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int, _ minute: Int = 0,
        utcOffsetHours: Int
    ) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: utcOffsetHours * 3_600)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: - Search

    @Test func testWhitespaceOnlySearchMatchesAll() async throws {
        let entries = [makeEntry()]
        let result = try await run(entries, query: query(text: "   \t  "))
        #expect(result.filteredCount == 1)
    }

    @Test func testCaseInsensitiveSearch() async throws {
        let a = makeEntry(name: "Morning Park")
        let b = makeEntry(name: "Evening Track")
        let result = try await run([a, b], query: query(text: "MORNING"))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testDiacriticInsensitiveSearch() async throws {
        let a = makeEntry(name: "Café Run")
        let result = try await run([a], query: query(text: "cafe"))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testChineseNameSearch() async throws {
        let a = makeEntry(name: "晨跑公园")
        let b = makeEntry(name: "Evening")
        let result = try await run([a, b], query: query(text: "晨跑"))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testQuotedPhraseSearch() async throws {
        let a = makeEntry(name: "Marina Bay Loop")
        let b = makeEntry(name: "Marina", notes: "Bay is far")
        let result = try await run([a, b], query: query(text: "\"Marina Bay\""))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testMultiTermANDAcrossFields() async throws {
        let a = makeEntry(name: "Morning", notes: "park loop")
        let b = makeEntry(name: "Morning Track")
        let result = try await run([a, b], query: query(text: "morning park"))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testSourceAndYearSearch() async throws {
        let a = makeEntry(
            name: "Long Run",
            source: .fit,
            start: Date(timeIntervalSince1970: 1_735_689_600) // 2025
        )
        let b = makeEntry(
            name: "Long Run",
            source: .gpx,
            start: Date(timeIntervalSince1970: 1_609_459_200) // 2021
        )
        let result = try await run([a, b], query: query(text: "2025 fit"))
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testStravaProviderSearchableButNotSourceFilter() async throws {
        let a = makeEntry(source: .fit, provider: .stravaBulkExport, filename: "activity.fit")
        let result = try await run([a], query: query(text: "strava"))
        #expect(result.matchingIDs == [a.id])

        let filtered = try await run(
            [a],
            query: query(filter: WorkoutLibraryFilter(source: .fit))
        )
        #expect(filtered.matchingIDs == [a.id])
    }

    // MARK: - Filters

    @Test func testFavoritesOnlyFilter() async throws {
        let a = makeEntry(favorite: true)
        let b = makeEntry(favorite: false)
        let result = try await run(
            [a, b],
            query: query(filter: WorkoutLibraryFilter(favorite: .favoritesOnly))
        )
        #expect(result.matchingIDs == [a.id])
    }

    @Test(arguments: [WorkoutLibrarySourceFilter.gpx, .tcx, .fit, .json])
    func testSourceFilters(filter: WorkoutLibrarySourceFilter) async throws {
        let gpx = makeEntry(source: .gpx)
        let tcx = makeEntry(source: .tcx)
        let fit = makeEntry(source: .fit)
        let json = makeEntry(source: .json)
        let all = [gpx, tcx, fit, json]
        let expected: UUID
        switch filter {
        case .gpx: expected = gpx.id
        case .tcx: expected = tcx.id
        case .fit: expected = fit.id
        case .json: expected = json.id
        default: Issue.record("unexpected source filter \(filter)"); return
        }
        let result = try await run(all, query: query(filter: WorkoutLibraryFilter(source: filter)))
        #expect(result.matchingIDs == [expected], "Failed for \(filter)")
    }

    @Test func testDataFilters() async throws {
        let a = makeEntry(hasHR: true, hasElev: false, hasLaps: false)
        let b = makeEntry(hasHR: false, hasElev: true, hasLaps: false)
        let c = makeEntry(hasHR: false, hasElev: false, hasLaps: true)
        let all = [a, b, c]

        var result = try await run(all, query: query(filter: WorkoutLibraryFilter(
            data: WorkoutLibraryDataFilters(requiresHeartRate: true)
        )))
        #expect(result.matchingIDs == [a.id])

        result = try await run(all, query: query(filter: WorkoutLibraryFilter(
            data: WorkoutLibraryDataFilters(requiresCorrectedElevation: true)
        )))
        #expect(result.matchingIDs == [b.id])

        result = try await run(all, query: query(filter: WorkoutLibraryFilter(
            data: WorkoutLibraryDataFilters(requiresRecordedLaps: true)
        )))
        #expect(result.matchingIDs == [c.id])
    }

    @Test func testLast30DaysFilterUsesInjectedNow() async throws {
        let recent = makeEntry(start: now.addingTimeInterval(-10 * 86_400))
        let old = makeEntry(start: now.addingTimeInterval(-60 * 86_400))
        let missing = makeEntry(start: nil)
        let result = try await run(
            [recent, old, missing],
            query: query(filter: WorkoutLibraryFilter(date: .last30Days))
        )
        #expect(result.matchingIDs == [recent.id])
    }

    @Test func testCurrentYearFilter() async throws {
        let inYear = makeEntry(start: Date(timeIntervalSince1970: 1_740_000_000)) // 2025-ish
        let prior = makeEntry(start: Date(timeIntervalSince1970: 1_700_000_000)) // 2023
        let result = try await run(
            [inYear, prior],
            query: query(filter: WorkoutLibraryFilter(date: .currentCalendarYear))
        )
        #expect(result.matchingIDs == [inYear.id])
    }

    @Test func testCustomRangeFilter() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let mid = Date(timeIntervalSince1970: 1_700_086_400)
        let end = Date(timeIntervalSince1970: 1_700_172_800)
        let a = makeEntry(start: mid)
        let b = makeEntry(start: Date(timeIntervalSince1970: 1_600_000_000))
        let result = try await run(
            [a, b],
            query: query(filter: WorkoutLibraryFilter(date: .custom(start: start, end: end)))
        )
        #expect(result.matchingIDs == [a.id])
    }

    @Test func testCustomRangeEndsAtNextMidnightWhenEndDayStartsAtOne() async throws {
        // Chile skips midnight into Sunday 6 September 2026: that day starts
        // at 01:00 -03:00 and 7 September at 00:00 -03:00. The end day's
        // start plus one day would be 01:00 on 7 September.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let endDay = cal.startOfDay(for: instant(2026, 9, 6, 12, utcOffsetHours: -3))
        #expect(endDay == instant(2026, 9, 6, 1, utcOffsetHours: -3))
        let filter = WorkoutLibraryDateFilter.custom(start: endDay, end: endDay)

        let bounds = WorkoutLibraryQueryService.resolveDateBounds(filter: filter, now: now, calendar: cal)
        #expect(bounds.start == endDay)
        #expect(bounds.end == instant(2026, 9, 7, 0, utcOffsetHours: -3))
        #expect(bounds.endExclusive)

        let lateOnEndDay = makeEntry(index: 0, start: instant(2026, 9, 6, 23, 30, utcOffsetHours: -3))
        let earlyNextDay = makeEntry(index: 1, start: instant(2026, 9, 7, 0, 30, utcOffsetHours: -3))
        let result = try await run(
            [lateOnEndDay, earlyNextDay],
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(date: filter),
                sort: .libraryOrder,
                now: now,
                calendar: cal
            )
        )
        #expect(result.matchingIDs == [lateOnEndDay.id])
    }

    @Test func testCustomRangeCoversWholeTwentyFiveHourEndDay() async throws {
        // Control: New York repeats 01:00-02:00 on 1 November 2026, so that
        // day runs 25 hours, from 00:00 -04:00 to 00:00 -05:00.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let endDay = cal.startOfDay(for: instant(2026, 11, 1, 12, utcOffsetHours: -5))
        #expect(endDay == instant(2026, 11, 1, 0, utcOffsetHours: -4))
        let filter = WorkoutLibraryDateFilter.custom(start: endDay, end: endDay)

        let bounds = WorkoutLibraryQueryService.resolveDateBounds(filter: filter, now: now, calendar: cal)
        #expect(bounds.start == endDay)
        #expect(bounds.end == instant(2026, 11, 2, 0, utcOffsetHours: -5))
        #expect(bounds.end?.timeIntervalSince(endDay) == TimeInterval(25 * 3_600))
        #expect(bounds.endExclusive)

        let lateOnEndDay = makeEntry(index: 0, start: instant(2026, 11, 1, 23, 30, utcOffsetHours: -5))
        let earlyNextDay = makeEntry(index: 1, start: instant(2026, 11, 2, 0, 30, utcOffsetHours: -5))
        let result = try await run(
            [lateOnEndDay, earlyNextDay],
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(date: filter),
                sort: .libraryOrder,
                now: now,
                calendar: cal
            )
        )
        #expect(result.matchingIDs == [lateOnEndDay.id])
    }

    // MARK: - Sort

    @Test func testDateNewestAndOldest() async throws {
        let older = makeEntry(index: 0, start: Date(timeIntervalSince1970: 1_000))
        let newer = makeEntry(index: 1, start: Date(timeIntervalSince1970: 2_000))
        let missing = makeEntry(index: 2, start: nil)

        var result = try await run([older, newer, missing], query: query(sort: .dateNewest))
        #expect(result.matchingIDs == [newer.id, older.id, missing.id])

        result = try await run([older, newer, missing], query: query(sort: .dateOldest))
        #expect(result.matchingIDs == [older.id, newer.id, missing.id])
    }

    @Test func testNameSortUsesDisplayFallback() async throws {
        let a = makeEntry(index: 0, name: "Alpha")
        let b = makeEntry(index: 1, name: "Bravo")
        let result = try await run([b, a], query: query(sort: .nameAZ))
        #expect(result.matchingIDs == [a.id, b.id])
    }

    @Test func testDistanceSort() async throws {
        let short = makeEntry(index: 0, distance: 1_000)
        let long = makeEntry(index: 1, distance: 10_000)
        let result = try await run([short, long], query: query(sort: .distanceLongest))
        #expect(result.matchingIDs == [long.id, short.id])
    }

    @Test func testPaceSortPutsInvalidAfterValid() async throws {
        let fast = makeEntry(index: 0, pace: 250)
        let slow = makeEntry(index: 1, pace: 400)
        let invalid = makeEntry(index: 2, pace: 0)
        let result = try await run([invalid, slow, fast], query: query(sort: .paceFastest))
        #expect(result.matchingIDs == [fast.id, slow.id, invalid.id])
    }

    @Test func testLibraryOrderPreserved() async throws {
        let a = makeEntry(index: 0)
        let b = makeEntry(index: 1)
        let c = makeEntry(index: 2)
        let result = try await run([c, a, b], query: query(sort: .libraryOrder))
        #expect(result.matchingIDs == [a.id, b.id, c.id])
    }

    @Test func testEqualValuesUseDeterministicTieBreak() async throws {
        let id1 = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let id2 = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let a = makeEntry(id: id2, index: 5, distance: 5_000)
        let b = makeEntry(id: id1, index: 3, distance: 5_000)
        let result = try await run([a, b], query: query(sort: .distanceLongest))
        // Equal distance → lower library index first, then UUID.
        #expect(result.matchingIDs == [b.id, a.id])
    }

    @Test(arguments: WorkoutLibrarySort.allCases)
    func testSortComparatorTransitivitySample(sort: WorkoutLibrarySort) {
        var entries: [WorkoutLibraryEntry] = []
        entries.reserveCapacity(20)
        for i in 0..<20 {
            let start: Date? = (i % 3 == 0) ? nil : Date(timeIntervalSince1970: Double(i * 1000))
            let distance = Double((i * 37) % 11) * 100
            let pace: Double = (i % 4 == 0) ? 0 : Double(200 + i)
            entries.append(makeEntry(index: i, start: start, distance: distance, pace: pace))
        }
        let sorted = WorkoutLibraryQueryService.sort(entries, by: sort)
        #expect(sorted.count == entries.count)
        for i in 0..<sorted.count {
            for j in (i + 1)..<sorted.count {
                let ordered = WorkoutLibraryQueryService.compare(sorted[i], sorted[j], by: sort)
                #expect(ordered || sorted[i].id == sorted[j].id, "Order violated for \(sort) at \(i),\(j)")
            }
        }
    }

    // MARK: - Performance / large library

    @Test func testTenThousandEntriesQueryWithoutRouteAccess() async throws {
        var entries: [WorkoutLibraryEntry] = []
        entries.reserveCapacity(10_000)
        let sources: [WorkoutSource] = [.gpx, .tcx, .fit, .json]
        for i in 0..<10_000 {
            let name: String
            if i % 7 == 0 {
                name = "Long name \(String(repeating: "x", count: 80)) \(i)"
            } else {
                name = "Run \(i)"
            }
            let notes: String? = (i % 11 == 0) ? String(repeating: "note ", count: 40) : nil
            let start: Date? = (i % 13 == 0)
                ? nil
                : Date(timeIntervalSince1970: Double(1_700_000_000 + i * 3600))
            let pace: Double = (i % 17 == 0) ? 0 : Double(240 + (i % 120))
            entries.append(makeEntry(
                index: i,
                favorite: i % 50 == 0,
                name: name,
                notes: notes,
                source: sources[i % 4],
                start: start,
                distance: Double(1_000 + (i % 100) * 100),
                pace: pace,
                hasHR: i % 5 == 0,
                hasElev: i % 6 == 0,
                hasLaps: i % 9 == 0
            ))
        }

        final class VisitCounter: Sendable {
            private let counter = Mutex(0)
            private(set) var count: Int {
                get { counter.withLock { $0 } }
                set { counter.withLock { $0 = newValue } }
            }
            func inc() {
                counter.withLock { $0 += 1 }
            }
        }
        let visits = VisitCounter()
        let service = WorkoutLibraryQueryService { _ in
            visits.inc()
        }
        let docs = Dictionary(uniqueKeysWithValues: entries.map {
            ($0.id, WorkoutLibrarySearchDocument.make(from: $0, calendar: calendar))
        })

        let result = try await service.execute(
            entries: entries,
            documents: docs,
            query: query(
                text: "run",
                filter: WorkoutLibraryFilter(
                    favorite: .all,
                    date: .allTime,
                    source: .gpx,
                    data: WorkoutLibraryDataFilters(requiresHeartRate: true)
                ),
                sort: .dateNewest
            )
        )

        #expect(visits.count == 10_000)
        #expect(result.totalCount == 10_000)
        #expect(result.filteredCount < result.totalCount)
        // Deterministic re-run.
        let result2 = try await service.execute(
            entries: entries,
            documents: docs,
            query: query(
                text: "run",
                filter: WorkoutLibraryFilter(
                    source: .gpx,
                    data: WorkoutLibraryDataFilters(requiresHeartRate: true)
                ),
                sort: .dateNewest
            )
        )
        #expect(result.matchingIDs == result2.matchingIDs)
    }

    @Test func testQueryCancellation() async {
        let entries = (0..<3).map { makeEntry(index: $0) }
        let cal = calendar
        let clock = now
        let docs = Dictionary(uniqueKeysWithValues: entries.map {
            ($0.id, WorkoutLibrarySearchDocument.make(from: $0, calendar: cal))
        })
        let service = WorkoutLibraryQueryService()
        let q = WorkoutLibraryQuery(
            searchText: "",
            filter: .default,
            sort: .nameAZ,
            now: clock,
            calendar: cal
        )
        // The gate holds the query until the task is cancelled, so the query
        // always starts in a cancelled task.
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let task = Task {
            for await _ in gate {}
            return try await service.execute(
                entries: entries,
                documents: docs,
                query: q
            )
        }
        task.cancel()
        openGate.finish()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    // MARK: - Search terms parser

    @Test func testSearchTermsParseQuotedAndUnquoted() {
        let terms = WorkoutLibrarySearchTerms.parse("  morning \"Marina Bay\" park  ")
        #expect(terms.terms == ["morning", "marina bay", "park"])
    }

    // MARK: - Sidebar policy

    @Test func testSidebarBoundsNoDuplicatesAndSelectedOverflow() {
        let favorites = (0..<10).map { i in
            RunWorkout(
                metadata: WorkoutMetadata(name: "Fav \(i)", startDate: Date(timeIntervalSince1970: Double(i))),
                summary: RunSummary(totalDistanceMeters: 1000)
            )
        }
        let recents = (0..<15).map { i in
            RunWorkout(
                metadata: WorkoutMetadata(
                    name: "Recent \(i)",
                    startDate: Date(timeIntervalSince1970: 1_000_000 + Double(i))
                ),
                summary: RunSummary(totalDistanceMeters: 1000)
            )
        }
        let old = RunWorkout(
            metadata: WorkoutMetadata(name: "Old", startDate: Date(timeIntervalSince1970: 100)),
            summary: RunSummary(totalDistanceMeters: 1000)
        )
        let workouts = favorites + recents + [old]
        let favoriteIDs = Set(favorites.map(\.id))

        let sections = WorkoutLibrarySidebarPolicy.sidebarSections(
            workouts: workouts.summaries,
            favoriteIDs: favoriteIDs,
            selectedWorkoutID: old.id
        )
        #expect(sections.favorites.count == WorkoutLibrarySidebarPolicy.favoriteCap)
        #expect(sections.recent.count == WorkoutLibrarySidebarPolicy.recentCap)
        #expect(sections.selectedOverflow?.id == old.id)

        let shown = Set(sections.favorites.map(\.id)).union(sections.recent.map(\.id))
        #expect(shown.isDisjoint(with: [old.id]) || sections.selectedOverflow == nil)
        #expect(Set(sections.favorites.map(\.id)).isDisjoint(with: Set(sections.recent.map(\.id))))
    }

    @Test func testSidebarRecentExcludesFavoritesBeyondFavoriteCap() {
        let favorites = (0..<(WorkoutLibrarySidebarPolicy.favoriteCap + 2)).map { index in
            RunWorkout(
                metadata: WorkoutMetadata(
                    name: "Fav \(index)",
                    startDate: Date(timeIntervalSince1970: 2_000 + Double(index))
                ),
                summary: RunSummary(totalDistanceMeters: 1000)
            )
        }
        let nonFavorites = (0..<2).map { index in
            RunWorkout(
                metadata: WorkoutMetadata(
                    name: "Recent \(index)",
                    startDate: Date(timeIntervalSince1970: 1_000 + Double(index))
                ),
                summary: RunSummary(totalDistanceMeters: 1000)
            )
        }
        let favoriteIDs = Set(favorites.map(\.id))

        let sections = WorkoutLibrarySidebarPolicy.sidebarSections(
            workouts: (favorites + nonFavorites).summaries,
            favoriteIDs: favoriteIDs,
            selectedWorkoutID: nil
        )

        #expect(sections.favorites.count == WorkoutLibrarySidebarPolicy.favoriteCap)
        #expect(Set(sections.recent.map(\.id)) == Set(nonFavorites.map(\.id)))
        #expect(Set(sections.recent.map(\.id)).isDisjoint(with: favoriteIDs))
    }

    // MARK: - Metadata policy

    @Test func testMetadataPolicyTrimsAndRejectsOverLimit() throws {
        let policy = WorkoutMetadataEditingPolicy.default
        let normalized = try policy.normalize(name: "  Hello  ", notes: "  line1\nline2  ")
        #expect(normalized.name == "Hello")
        #expect(normalized.notes == "line1\nline2")
        #expect(try policy.normalize(name: "Hill\nrepeats\r\n5 km", notes: nil).name == "Hill repeats 5 km")

        #expect(try policy.normalize(name: "   ", notes: "").name == nil)
        #expect(try policy.normalize(name: "   ", notes: "").notes == nil)

        #expect(throws: (any Error).self) {
            try policy.normalize(name: String(repeating: "a", count: 201), notes: nil)
        }
        #expect(throws: (any Error).self) {
            try policy.normalize(name: "ok", notes: "a\0b")
        }
    }
}

@Suite struct WorkoutLibraryQueryCaseTests {
    struct SearchRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let filename: String?
        let device: String?
        let searchText: String
    }

    @Test(arguments: [
        SearchRow(testDescription: "testOriginalFilenameSearch", filename: "race_day.gpx", device: nil, searchText: "race_day"),
        SearchRow(testDescription: "testDeviceSearch", filename: nil, device: "Forerunner 955", searchText: "forerunner"),
    ])
    func filenameAndDeviceAreSearchable(_ row: SearchRow) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let entry = WorkoutLibraryEntry(
            id: UUID(),
            libraryIndex: 0,
            isFavorite: false,
            displayName: "Run",
            metadataName: "Run",
            notes: nil,
            activityType: "running",
            deviceName: row.device,
            source: .gpx,
            importProvider: nil,
            originalFilename: row.filename,
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            totalDistanceMeters: 5_000,
            activePaceSecondsPerKilometer: 300,
            totalElapsedSeconds: 1_800,
            hasHeartRate: false,
            hasCorrectedElevation: false,
            hasRecordedLaps: false,
            nameNotesRevision: "Run|"
        )
        let query = WorkoutLibraryQuery(
            searchText: row.searchText,
            filter: .default,
            sort: .libraryOrder,
            now: Date(timeIntervalSince1970: 1_735_689_600), // 2025-01-01 00:00 UTC
            calendar: calendar
        )
        let result = try await WorkoutLibraryQueryService().execute(
            entries: [entry],
            documents: [entry.id: WorkoutLibrarySearchDocument.make(from: entry, calendar: calendar)],
            query: query
        )
        #expect(result.matchingIDs == [entry.id])
    }
}
