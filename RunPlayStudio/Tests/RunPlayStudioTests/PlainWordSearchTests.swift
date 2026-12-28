import AppKit
import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

@Suite struct PlainWordSearchTests {
    typealias Reading = PlainWordReading

    /// Monday 28 December 2026, noon.
    nonisolated static let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12))!
    nonisolated static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()
    static let race = WorkoutTag(name: "Race")
    static let tempo = WorkoutTag(name: "Tempo")

    static func query(_ reading: Reading) -> PlainWordQuery? {
        PlainWordQuery(reading, tags: [race, tempo], now: now, calendar: utc)
    }

    /// The filter for whole days.
    static func days(_ start: String, _ end: String) throws -> WorkoutLibraryDateFilter {
        let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        return .custom(start: try day.parse(start), end: try day.parse(end).addingTimeInterval(86_399))
    }

    static func since(_ day: String) throws -> WorkoutLibraryDateFilter {
        guard case .custom(let start, _) = try days(day, day) else { return .allTime }
        return .custom(start: start, end: nil)
    }

    // MARK: - Conversion

    @Test func testDistanceUnitsAndComparisons() throws {
        func meters(
            _ comparison: Reading.Comparison, _ value: Double, _ upper: Double = 0, _ unit: Reading.Distance.Unit = .kilometres
        ) -> WorkoutLibraryLimit? {
            Self.query(Reading(distance: .init(comparison: comparison, value: value, upperValue: upper, unit: unit)))?
                .filter.limits?.distanceMeters
        }
        #expect(meters(.exactly, 10) == WorkoutLibraryLimit(minimum: 9_500, maximum: 10_500))
        #expect(meters(.atLeast, 5, 0, .miles) == WorkoutLibraryLimit(minimum: 8_046.72))
        #expect(meters(.atMost, 1, 0, .marathons) == WorkoutLibraryLimit(maximum: 42_195))
        #expect(meters(.between, 8, 12) == WorkoutLibraryLimit(minimum: 8_000, maximum: 12_000))
        #expect(meters(.between, 12, 8) == nil)
        #expect(meters(.atLeast, -1) == nil)
    }

    @Test func testDurationAndPace() throws {
        let zero = Reading.Clock(hours: 0, minutes: 0, seconds: 0)
        let duration = Reading.Duration(comparison: .atMost, value: .init(hours: 1, minutes: 30, seconds: 0), upperValue: zero)
        #expect(Self.query(Reading(duration: duration))?.filter.limits?.elapsedSeconds == WorkoutLibraryLimit(maximum: 5_400))

        func pace(_ comparison: Reading.Pace.PaceComparison, _ minutes: Int, per unit: Reading.Pace.Unit) -> WorkoutLibraryLimit? {
            let pace = Reading.Pace(comparison: comparison, minutes: minutes, seconds: 0, upperMinutes: 0, upperSeconds: 0, per: unit)
            return Self.query(Reading(pace: pace))?.filter.limits?.activePaceSecondsPerKilometer
        }
        #expect(pace(.fasterThan, 5, per: .kilometre) == WorkoutLibraryLimit(maximum: 300))
        #expect(try #require(pace(.slowerThan, 8, per: .mile)?.minimum).isApproximately(298.258))
        #expect(pace(.fasterThan, -5, per: .kilometre) == nil)
    }

    @Test func testPeriods() throws {
        func date(_ kind: Reading.Period.Kind, _ relation: Reading.Period.Relation = .during) -> WorkoutLibraryDateFilter? {
            Self.query(Reading(periods: [.init(kind: kind, relation: relation)]))?.filter.date
        }
        #expect(date(.thisYear) == .currentCalendarYear)
        #expect(try date(.yesterday) == Self.days("2026-12-27", "2026-12-27"))
        #expect(try date(.lastWeek) == Self.days("2026-12-21", "2026-12-27"))
        #expect(try date(.lastMonth) == Self.days("2026-11-01", "2026-11-30"))
        #expect(try date(.lastYear) == Self.days("2025-01-01", "2025-12-31"))
        #expect(try date(.lastYear, .since) == Self.since("2025-01-01"))
        #expect(try date(.thisYear, .before) == Self.days("1970-01-01", "2025-12-31"))

        func last(_ kind: Reading.When.Kind, _ count: Int) -> WorkoutLibraryDateFilter? {
            Self.query(Reading(when: .init(kind: kind, count: count, date: .none, endDate: .none)))?.filter.date
        }
        #expect(last(.lastDays, 30) == .last30Days)
        #expect(last(.lastDays, 0) == nil)
        #expect(last(.lastWeeks, 2) == .custom(start: Self.now.addingTimeInterval(-14 * 86_400), end: Self.now))
    }

    @Test func testNamedDates() throws {
        func date(
            _ kind: Reading.When.Kind, _ date: Reading.NamedDate, to end: Reading.NamedDate = .none
        ) -> WorkoutLibraryDateFilter? {
            Self.query(Reading(when: .init(kind: kind, count: 0, date: date, endDate: end)))?.filter.date
        }
        #expect(try date(.onDate, .init(year: 2024, month: 2, day: 0)) == Self.days("2024-02-01", "2024-02-29"))
        // The latest one that has started.
        #expect(try date(.onDate, .init(year: 0, month: 12, day: 29)) == Self.days("2025-12-29", "2025-12-29"))
        #expect(try date(.onDate, .init(year: 0, month: 2, day: 29)) == Self.days("2024-02-29", "2024-02-29"))
        #expect(date(.onDate, .init(year: 2025, month: 2, day: 29)) == nil)
        #expect(try date(.beforeDate, .init(year: 2023, month: 0, day: 0)) == Self.days("1970-01-01", "2022-12-31"))
        #expect(try date(.fromDateToDate, .init(year: 0, month: 11, day: 0), to: .init(year: 0, month: 2, day: 0))
            == Self.days("2025-11-01", "2026-02-28"))
        #expect(date(.fromDateToDate, .init(year: 2025, month: 3, day: 0), to: .init(year: 2024, month: 3, day: 0)) == nil)
    }

    /// On 1 May 2026, so August has not started.
    @Test func testAPeriodGivesTheDatesTheirYear() throws {
        let may = try #require(Self.utc.date(from: DateComponents(year: 2026, month: 5, day: 1)))
        func date(
            _ periods: [Reading.Period.Kind], _ kind: Reading.When.Kind, _ month: Int, to endMonth: Int = 0
        ) -> WorkoutLibraryDateFilter? {
            let when = Reading.When(
                kind: kind, count: 0, date: .init(year: 0, month: month, day: 0), endDate: .init(year: 0, month: endMonth, day: 0)
            )
            let reading = Reading(periods: periods.map { .init(kind: $0) }, when: when)
            return PlainWordQuery(reading, tags: [], now: may, calendar: Self.utc)?.filter.date
        }
        #expect(try date([.thisYear], .fromDateToDate, 2, to: 8) == Self.days("2026-02-01", "2026-08-31"))
        #expect(try date([.lastYear], .fromDateToDate, 2, to: 8) == Self.days("2025-02-01", "2025-08-31"))
        #expect(try date([.thisYear], .onDate, 8) == Self.days("2026-08-01", "2026-08-31"))
        #expect(try date([.lastYear, .thisYear], .fromDateToDate, 11, to: 2) == Self.days("2025-11-01", "2026-02-28"))
        #expect(try date([], .onDate, 8) == Self.days("2025-08-01", "2025-08-31"))
    }

    @Test func testTheYearInThePhraseCounts() {
        let invented = Reading.When(kind: .onDate, count: 0, date: .init(year: 2021, month: 8, day: 0), endDate: .none)
        #expect(invented.withYear(saidIn: "August").date.year == 0)
        #expect(invented.withYear(saidIn: "２０２５年８月").date.year == 2025)
        let before = Reading.When(kind: .beforeDate, count: 0, date: .none, endDate: .none)
        #expect(before.withYear(saidIn: "2023年以前").date.year == 2023)
    }

    @Test func testTagsAndLeftoverWords() throws {
        let query = try #require(Self.query(Reading(tags: ["Race", "Tempo"], otherWords: ["Anna"])))
        #expect(query.filter.tags == .selected(tagIDs: [Self.race.id, Self.tempo.id], match: .all))
        #expect(query.searchText == "Anna")
        // Words alone are a normal search.
        #expect(Self.query(Reading(otherWords: ["Anna"])) == nil)
        #expect(Self.query(Reading(order: .fastest))?.sort == .paceFastest)
    }

    // MARK: - Fixed words

    /// The reading, and whether anything is left for the model.
    private func read(_ sentence: String, tags: [String] = []) -> (reading: Reading, needsModel: Bool) {
        var text = PlainWordText(sentence)
        let reading = PlainWordLexicon.read(&text, tagNames: tags)
        return (reading, PlainWordLexicon.hasContent(text.rest))
    }

    @Test(arguments: [
        ("favourite FIT runs with laps and heart rate, fastest first, last month", PlainWordReading.Period.Kind.lastMonth),
        ("上個月有心率和圈數的收藏FIT跑步，按最快排序", .lastMonth),
        ("上个月有心率和分圈的收藏ＦＩＴ跑步，最快", .lastMonth),
    ])
    func testFixedWordsNeedNoModel(sentence: String, period: PlainWordReading.Period.Kind) {
        let expected = Reading(
            periods: [.init(kind: period)], order: .fastest, favourite: true, heartRate: true, laps: true, fileFormat: .fit
        )
        #expect(read(sentence).reading == expected)
        #expect(!read(sentence).needsModel)
        #expect(read("half marathons over 2 hours").needsModel)
    }

    @Test(arguments: [
        "runs without laps", "runs without any recorded laps or heart rate", "runs that don't have heart rate",
        "没有心率的跑步", "沒有圈數和心率的跑步", "不带心率的跑步",
    ])
    func testANegatedWordTurnsNothingOn(sentence: String) {
        #expect(read(sentence).reading == Reading())
        #expect(!read(sentence).needsModel)
    }

    @Test func testANegationEndsWithItsWords() {
        #expect(read("runs without laps, with heart rate").reading == Reading(heartRate: true))
        #expect(read("没有圈数的收藏跑步").reading == Reading(favourite: true))
    }

    @Test func testTagNamesComeFirst() {
        let tags = ["Race", "Tempo", "Fast laps", "節奏跑", "最快路线", "All"]
        #expect(read("Race AND tempo", tags: tags).reading.tags == ["Race", "Tempo"])
        #expect(read("all fast laps", tags: tags).reading == Reading(tags: ["Fast laps"]))
        #expect(read("标签为最快路线的跑步", tags: tags).reading == Reading(tags: ["最快路线"]))
        // The tag's own spelling, whatever script was typed.
        #expect(read("节奏跑", tags: tags).reading.tags == ["節奏跑"])
        #expect(read("runs tagged all", tags: tags).reading.tags == ["All"])
        #expect(read("races without tempo", tags: tags).reading.tags.isEmpty)
    }

    @Test(arguments: [
        ("前天", PlainWordReading.Period.Kind.dayBeforeYesterday), ("the day before yesterday", .dayBeforeYesterday),
        ("上上周", .weekBeforeLast), ("上上週", .weekBeforeLast), ("上上星期", .weekBeforeLast), ("上上個星期", .weekBeforeLast),
        ("the week before last", .weekBeforeLast),
        ("上上个月", .monthBeforeLast), ("上上個月", .monthBeforeLast), ("the month before last", .monthBeforeLast),
        ("前年", .yearBeforeLast), ("the year before last", .yearBeforeLast),
    ])
    func testTwoPeriodsAgo(words: String, kind: PlainWordReading.Period.Kind) throws {
        #expect(read(words).reading == Reading(periods: [.init(kind: kind)]))
        #expect(!read(words).needsModel)
        let expected = switch kind {
        case .dayBeforeYesterday: try Self.days("2026-12-26", "2026-12-26")
        case .weekBeforeLast: try Self.days("2026-12-14", "2026-12-20")
        case .monthBeforeLast: try Self.days("2026-10-01", "2026-10-31")
        default: try Self.days("2024-01-01", "2024-12-31")
        }
        #expect(Self.query(read(words).reading)?.filter.date == expected)
    }

    @Test func testAShorterPeriodDoesNotMatchInsideALongerOne() throws {
        for words in ["大前天", "大前年", "上上上周", "上上周三", "上上上个月"] {
            #expect(read(words).reading == Reading(), "\(words)")
            #expect(read(words).needsModel, "\(words)")
        }
        #expect(read("上周").reading.periods == [.init(kind: .lastWeek)])
        #expect(read("since the week before last").reading.periods == [.init(kind: .weekBeforeLast, relation: .since)])
        let march = Reading.When(kind: .onDate, count: 0, date: .init(year: 0, month: 3, day: 0), endDate: .none)
        #expect(try Self.query(Reading(periods: [.init(kind: .yearBeforeLast)], when: march))?.filter.date
            == Self.days("2024-03-01", "2024-03-31"))
    }

    @Test(arguments: [
        "10K", "5 miles", "10公里", "半马", "Laps", "2025", "May", "3月", "last month", "收藏", "两小时", "42", "十", "21.1 km", "2025年3月", "一个半小时",
    ])
    func testATagWithANormalMeaningNeedsATagWord(name: String) {
        let tags = ["Hills", "Sunday", "晨跑", name]
        #expect(read("\(name) runs", tags: tags).reading == read("\(name) runs").reading)
        #expect(read("Hills and \(name)", tags: tags).reading.tags == ["Hills"])
        #expect(read("runs tagged \(name)", tags: tags).reading == Reading(tags: [name]))
        #expect(read("runs tagged with Hills, Sunday and \(name)", tags: tags).reading == Reading(tags: ["Hills", "Sunday", name]))
        #expect(read("標籤為\(name)和晨跑的跑步", tags: tags).reading == Reading(tags: [name, "晨跑"]))
        #expect(read("标签为晨跑、\(name)", tags: tags).reading == Reading(tags: ["晨跑", name]))
        // The tag word can also follow the name.
        #expect(read("runs with the \(name) tag", tags: tags).reading == Reading(tags: [name]))
        #expect(read("带\(name)标签的跑步", tags: tags).reading == Reading(tags: [name]))
        #expect(read("帶\(name)標籤的跑步", tags: tags).reading == Reading(tags: [name]))
        // The list has ended.
        #expect(read("tagged Hills with \(name)", tags: tags).reading.tags == ["Hills"])
    }

    @Test func testATagWordAfterTheNames() {
        let tags = ["半马", "10K", "晨跑"]
        #expect(read("带半马和10K标签的跑步", tags: tags).reading == Reading(tags: ["半马", "10K"]))
        #expect(read("runs with the 半马, 晨跑 and 10K tags", tags: tags).reading == Reading(tags: ["半马", "晨跑", "10K"]))
        #expect(!read("带半马和10K标签的跑步", tags: tags).needsModel)
        for sentence in ["没有半马标签", "沒有半馬標籤的跑步", "没有半马和10K标签的跑步", "runs without the 10K tag"] {
            #expect(read(sentence, tags: tags).reading == Reading(), "\(sentence)")
        }
        // The tag word belongs to the name after it.
        let halfMarathon = read("半马").reading.distance
        #expect(read("半马标签为晨跑", tags: tags).reading == Reading(distance: halfMarathon, tags: ["晨跑"]))
        // The list has ended.
        #expect(read("带10K标签的半马", tags: tags).reading == Reading(distance: halfMarathon, tags: ["10K"]))
    }

    @Test(arguments: ["Sunday", "周日", "10K race", "Week 3", "Fast laps", "半马训练"])
    func testAnyOtherTagNeedsNoTagWord(name: String) {
        #expect(read("\(name) runs", tags: [name]).reading == Reading(tags: [name]))
    }

    @Test func testANameKeepsItsSpelling() throws {
        let text = PlainWordText("淡水河邊的跑步")
        let range = try #require(text.ranges(of: "淡水河边").first)
        #expect(text[range] == "淡水河邊")
    }

    // MARK: - Applying an answer

    /// A model that answers when the test says so, even after a cancel.
    private final class HeldAnswer {
        private let asked = AsyncStream.makeStream(of: String.self)
        private var answer: CheckedContinuation<Reading?, Never>?
        private(set) var questionCount = 0

        var reader: PlainWordReader {
            PlainWordReader(isAvailable: { true }, read: { sentence, _ in
                let reading = await withCheckedContinuation {
                    self.answer = $0
                    self.questionCount += 1
                    self.asked.continuation.yield(sentence)
                }
                guard let reading else { throw CocoaError(.featureUnsupported) }
                return reading
            })
        }

        /// Wait for the question, and return its sentence.
        func question() async -> String? {
            for await sentence in asked.stream { return sentence }
            return nil
        }

        func give(_ reading: Reading?) {
            answer?.resume(returning: reading)
        }
    }

    private func makeLibrary(_ reader: PlainWordReader) async -> WorkoutLibraryViewModel {
        let library = WorkoutLibraryViewModel(calendar: Self.utc, plainWordReader: reader, announcementPolicy: .silent())
        library.nowProvider = { Self.now }
        let run = RunWorkout(
            metadata: WorkoutMetadata(name: "Loop", startDate: Self.now),
            source: .gpx,
            summary: RunSummary(totalDistanceMeters: 10_000, totalElapsedSeconds: 2_900)
        )
        library.replaceLibrary(workouts: [run].summaries, favoriteIDs: [])
        library.sourceFilter = .gpx
        library.searchText = "10 km runs"
        return library
    }

    private let tenKilometres = Reading(distance: .init(comparison: .exactly, value: 10, upperValue: 0, unit: .kilometres))

    @Test func testAnAnswerReplacesTheSearchAndFilters() async throws {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        library.plainWordSearch.start(in: library)
        _ = await model.question()
        #expect(library.plainWordSearch.phase == .reading)
        model.give(tenKilometres)
        await library.plainWordSearch.task?.value
        await library.queryTask?.value

        #expect(library.searchText.isEmpty)
        #expect(library.sourceFilter == .all)
        #expect(library.filteredCount == 1)
        #expect(library.plainWordSummary == library.limits.distanceSummary)
        library.plainWordSearch.undo(in: library)
        #expect(library.plainWordSummary == nil)
        #expect(library.searchText == "10 km runs")
        #expect(library.sourceFilter == .gpx)
        #expect(library.limits == .none)
    }

    /// The long line of an applied search once made the page taller than the
    /// window, and its centred message was then below the window.
    @Test func testALongSummaryKeepsThePageInsideTheWindow() async throws {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        let clock = { Reading.Clock(hours: $0, minutes: 30, seconds: 0) }
        var reading = Reading(distance: .init(comparison: .between, value: 50, upperValue: 60, unit: .kilometres))
        reading.duration = .init(comparison: .between, value: clock(1), upperValue: clock(2))
        library.plainWordSearch.start(in: library)
        _ = await model.question()
        model.give(reading)
        await library.plainWordSearch.task?.value
        await library.queryTask?.value
        #expect(library.loadState == .emptyFilters)

        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkoutLibraryView(
            appState: appState, viewModel: library, organization: appState.libraryOrganization
        ).fillsWorkspace())
        window.setContentSize(NSSize(width: 700, height: 500))
        window.layoutIfNeeded()
        func heights(_ view: NSView) -> [CGFloat] { [view.frame.height] + view.subviews.flatMap(heights) }
        let page = try #require(window.contentView)
        let tallest = try #require(heights(page).max())
        #expect(tallest <= window.frame.height)
    }

    @Test func testALeftoverNameIsNotReadAgain() async {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        library.plainWordSearch.start(in: library)
        _ = await model.question()
        #expect(library.plainWordSearch.isOffered(in: library))
        var reading = tenKilometres
        reading.otherWords = ["Priya"]
        model.give(reading)
        await library.plainWordSearch.task?.value
        await library.queryTask?.value
        #expect(library.loadState == .emptySearch(query: "Priya"))
        let summary = library.plainWordSummary

        #expect(!library.plainWordSearch.isOffered(in: library))
        library.plainWordSearch.start(in: library)
        await library.plainWordSearch.task?.value
        #expect(model.questionCount == 1)
        #expect(summary != nil && library.plainWordSummary == summary)

        // Also when a filter changes, but not for new words.
        library.sourceFilter = .fit
        #expect(!library.plainWordSearch.isOffered(in: library))
        library.sourceFilter = .all
        library.searchText = "Priya 5 km"
        #expect(library.plainWordSearch.isOffered(in: library))
    }

    @Test func testUndoAfterALeftoverNameThatMatchesNoRuns() async {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        library.plainWordSearch.start(in: library)
        _ = await model.question()
        var reading = tenKilometres
        reading.otherWords = ["Priya"]
        model.give(reading)
        await library.plainWordSearch.task?.value
        await library.queryTask?.value
        library.plainWordSearch.start(in: library)
        library.plainWordSearch.undo(in: library)
        #expect(library.searchText == "10 km runs")
        #expect(library.plainWordSearch.isOffered(in: library))
    }

    /// What can end a search, also while it waits for the normal search.
    enum End: CaseIterable { case newText, leavingThePage, otherCollection }

    @Test(arguments: End.allCases, [false, true])
    func testAnEndedSearchChangesNothing(end: End, whileReading: Bool) async {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        // The same search and filters, so only the collection differs.
        let collection = WorkoutSmartCollection(name: "Same", query: library.currentSavedQuery())
        library.applySmartCollectionChange([collection])
        library.plainWordSearch.start(in: library)
        let task = library.plainWordSearch.task
        if whileReading { _ = await model.question() }
        switch end {
        case .newText: library.searchText = "newer"
        case .leavingThePage: library.plainWordSearch.cancel()
        case .otherCollection: library.openSmartCollection(id: collection.id)
        }
        #expect(library.plainWordSearch.phase == .idle)
        model.give(tenKilometres)
        await task?.value
        await library.queryTask?.value

        #expect(model.questionCount == (whileReading ? 1 : 0))
        #expect(library.plainWordSearch.phase == .idle)
        #expect(library.searchText == (end == .newText ? "newer" : "10 km runs"))
        #expect(library.limits == .none)
        #expect(!library.isCollectionModified)
    }

    @Test func testASearchThatFindsRunsAsksNothing() async {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        library.searchText = "Loop"
        library.plainWordSearch.start(in: library)
        await library.plainWordSearch.task?.value
        #expect(library.loadState == .ready)
        #expect(model.questionCount == 0)
    }

    @Test(arguments: [(PlainWordReading(), .notUnderstood), (nil, .failed)] as [(PlainWordReading?, PlainWordSearch.Phase)])
    func testNothingUsableKeepsTheSearch(answer: PlainWordReading?, phase: PlainWordSearch.Phase) async {
        let model = HeldAnswer()
        let library = await makeLibrary(model.reader)
        library.plainWordSearch.start(in: library)
        _ = await model.question()
        model.give(answer)
        await library.plainWordSearch.task?.value

        #expect(library.plainWordSearch.phase == phase)
        #expect(library.searchText == "10 km runs")
        #expect(library.sourceFilter == .gpx)

        // A second try that still waits ends with the page too.
        library.plainWordSearch.start(in: library)
        let second = library.plainWordSearch.task
        library.plainWordSearch.cancel()
        await second?.value
        #expect(model.questionCount == 1)
    }
}

private extension PlainWordReading.NamedDate {
    static let none = Self(year: 0, month: 0, day: 0)
}

private extension Double {
    func isApproximately(_ other: Double) -> Bool { abs(self - other) < 0.001 }
}
