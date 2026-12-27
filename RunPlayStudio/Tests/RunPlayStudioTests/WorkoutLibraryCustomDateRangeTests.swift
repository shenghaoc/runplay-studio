import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The From and To row that edits a custom All Runs date range: what each
/// picker shows and offers, and what an edit applies.
@Suite struct WorkoutLibraryCustomDateRangeTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func day(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 0,
        minute: Int = 0,
        second: Int = 0,
        calendar: Calendar = utc
    ) -> Date {
        calendar.date(
            from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        )!
    }

    private static func calendar(_ timeZone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        return calendar
    }

    private let utc = WorkoutLibraryCustomDateRangeTests.utc

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        Self.day(year, month, day, hour: hour, minute: minute, second: second)
    }

    /// A view model whose remembered custom dates do not depend on today.
    private func makeViewModel(calendar: Calendar = utc) -> WorkoutLibraryViewModel {
        let vm = WorkoutLibraryViewModel(calendar: calendar, announcementPolicy: .silent())
        vm.customDateStart = day(2026, 1, 1)
        vm.customDateEnd = day(2026, 12, 31)
        return vm
    }

    private func makeViewModel(start: Date, end: Date?, calendar: Calendar = utc) -> WorkoutLibraryViewModel {
        let vm = makeViewModel(calendar: calendar)
        vm.dateFilter = .custom(start: start, end: end)
        return vm
    }

    // MARK: - Picking a date

    @Test func testARangeMayStartAndEndOnTheSameDay() {
        // The query compares days, so a start later in the day than the
        // end's time of day still includes that whole day.
        let vm = makeViewModel(start: day(2026, 10, 1, hour: 8), end: day(2026, 10, 14, hour: 7))
        let sameDayEvening = day(2026, 10, 14, hour: 20)

        vm.pickCustomDateStart(sameDayEvening)

        #expect(vm.dateFilter == .custom(start: sameDayEvening, end: day(2026, 10, 14, hour: 7)))
    }

    @Test func testAnEndPickedBeforeTheStartDayIsClampedToTheStartDay() {
        let vm = makeViewModel(start: day(2026, 10, 10, hour: 15), end: day(2026, 10, 20))

        vm.setCustomDateEnd(day(2026, 10, 3))

        #expect(vm.dateFilter == .custom(start: day(2026, 10, 10, hour: 15), end: day(2026, 10, 10)))
    }

    @Test func testAStartPickedAfterTheEndDayIsClampedToTheEndDay() {
        let vm = makeViewModel(start: day(2026, 10, 1), end: day(2026, 10, 10))

        vm.pickCustomDateStart(day(2026, 10, 18))

        #expect(vm.dateFilter == .custom(start: day(2026, 10, 10, hour: 23, minute: 59, second: 59), end: day(2026, 10, 10)))
    }

    // MARK: - The To checkbox

    @Test func testTurningToOffOpensTheRangeAndKeepsShowingItsDate() {
        let end = day(2026, 10, 14, hour: 7)
        let vm = makeViewModel(start: day(2026, 10, 1), end: end)

        vm.setCustomDateEnd(nil)

        #expect(vm.dateFilter == .custom(start: day(2026, 10, 1), end: nil))
        #expect(vm.customDateEnd == end)
    }

    @Test func testTurningToOnNeverEndsTheRangeBeforeItsFromDay() {
        // From was moved past the To picker's date while To was off.
        let vm = makeViewModel(start: day(2026, 10, 1), end: nil)
        vm.customDateEnd = day(2026, 10, 5)
        vm.pickCustomDateStart(day(2026, 10, 20, hour: 15))
        #expect(vm.customDateEnd == day(2026, 10, 20))

        vm.setCustomDateEnd(vm.customDateEnd)

        #expect(vm.dateFilter == .custom(start: day(2026, 10, 20, hour: 15), end: day(2026, 10, 20)))
    }

    // MARK: - What each picker offers

    @Test func testThePickersOfferEveryDateOnTheirOpenSide() {
        let vm = makeViewModel(start: day(2022, 1, 1), end: nil)

        #expect(vm.customDateStartChoices == Date.distantPast...Date.distantFuture)
        #expect(vm.customDateEndChoices == day(2022, 1, 1)...Date.distantFuture)
    }

    @Test func testAPickerStopsAtTheOtherDatesDay() {
        let vm = makeViewModel(start: day(2026, 10, 1, hour: 8), end: day(2026, 10, 14, hour: 7))

        #expect(vm.customDateStartChoices == Date.distantPast...day(2026, 10, 14, hour: 23, minute: 59, second: 59))
        #expect(vm.customDateEndChoices == day(2026, 10, 1)...Date.distantFuture)
    }

    @Test func testTheEndDayFollowsTheCalendarAcrossADaylightSavingChange() {
        // Clocks in New York go back on 1 November 2026, a 25-hour day.
        let newYork = Self.calendar("America/New_York")
        let end = Self.day(2026, 11, 1, hour: 9, calendar: newYork)
        let vm = makeViewModel(start: Self.day(2026, 10, 1, calendar: newYork), end: end, calendar: newYork)

        let lastStart = vm.customDateStartChoices.upperBound

        #expect(lastStart.addingTimeInterval(1) == Self.day(2026, 11, 2, calendar: newYork))
        #expect(newYork.startOfDay(for: lastStart) == newYork.startOfDay(for: end))
    }

    @Test func testTheEndDayStaysOnItsDayWhenTheDayStartsAtOneInTheMorning() throws {
        // Chile skips midnight on 6 September 2026, so that day starts at
        // 01:00 and the next one at 00:00.
        let santiago = Self.calendar("America/Santiago")
        let end = Self.day(2026, 9, 6, hour: 12, calendar: santiago)
        let vm = makeViewModel(start: Self.day(2026, 9, 1, hour: 12, calendar: santiago), end: end, calendar: santiago)

        let lastStart = vm.customDateStartChoices.upperBound
        vm.pickCustomDateStart(Self.day(2026, 9, 7, minute: 30, calendar: santiago))

        #expect(lastStart.addingTimeInterval(1) == Self.day(2026, 9, 7, calendar: santiago))
        let start = try #require(vm.customDateRange?.start)
        #expect(santiago.startOfDay(for: start) == santiago.startOfDay(for: end))
    }

    // MARK: - Query semantics

    @Test func testTheQueryLeavesARangeWithNoToDateUnbounded() {
        let bounds = WorkoutLibraryQueryService.resolveDateBounds(
            filter: .custom(start: day(2023, 6, 1, hour: 12), end: nil),
            now: day(2026, 10, 15),
            calendar: utc
        )

        #expect(bounds.start == day(2023, 6, 1))
        #expect(bounds.end == nil)
    }

    // MARK: - View model

    private func makeWorkout(name: String, start: Date) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .gpx,
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_800)
        )
    }

    /// The Date submenu row `choice`, wired as WorkoutLibraryView wires it.
    private func dateMenuCheck(
        _ choice: WorkoutLibraryDateMenuChoice,
        of vm: WorkoutLibraryViewModel
    ) -> Binding<Bool> {
        choice.menuCheck(
            filter: { vm.dateFilter },
            customRange: { (vm.customDateStart, vm.customDateEnd) },
            setFilter: { vm.dateFilter = $0 }
        )
    }

    private func openCollection(
        start: Date,
        in vm: WorkoutLibraryViewModel = WorkoutLibraryViewModel(calendar: WorkoutLibraryCustomDateRangeTests.utc, announcementPolicy: .silent())
    ) -> (WorkoutLibraryViewModel, WorkoutSmartCollection) {
        let collection = WorkoutSmartCollection(
            name: "Since 2022",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(date: .custom(start: start, end: nil))
            )
        )
        vm.replaceLibrary(
            workouts: [],
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(smartCollections: [collection])
        )
        vm.openSmartCollection(id: collection.id)
        return (vm, collection)
    }

    @Test func testTheRowShowsOnlyWhileACustomRangeIsActive() {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())
        #expect(vm.customDateRange == nil)

        vm.dateFilter = .last90Days
        #expect(vm.customDateRange == nil)

        vm.dateFilter = .custom(start: vm.customDateStart, end: vm.customDateEnd)
        #expect(vm.customDateRange != nil)

        vm.clearFilters()
        #expect(vm.customDateRange == nil)
    }

    @Test func testOpeningACollectionWithNoToDateShowsToOffWithoutModifyingIt() throws {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)

        let row = try #require(vm.customDateRange)

        #expect(row.start == savedStart)
        #expect(row.end == nil)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    @Test func testEditingTheStartOfACollectionWithNoToDateKeepsItOpenUntilReverted() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)
        let newStart = day(2023, 6, 1)

        vm.pickCustomDateStart(newStart)

        #expect(vm.dateFilter == .custom(start: newStart, end: nil))
        #expect(vm.currentSavedQuery().filter.date == .custom(start: newStart, end: nil))
        #expect(vm.customDateStart == newStart)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))

        vm.revertActiveCollection()

        #expect(vm.dateFilter == .custom(start: savedStart, end: nil))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    @Test func testTurningToOnInACollectionAppliesTheRememberedDate() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)
        let rememberedEnd = vm.customDateEnd

        vm.setCustomDateEnd(rememberedEnd)

        #expect(vm.dateFilter == .custom(start: savedStart, end: rememberedEnd))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))
    }

    @Test func testAnEditThatChangesNothingLeavesACollectionUnmodified() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)

        vm.pickCustomDateStart(savedStart)
        vm.setCustomDateEnd(nil)

        #expect(vm.dateFilter == .custom(start: savedStart, end: nil))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    /// SwiftUI writes a control's value back after Revert changes it, which is
    /// no edit of the query.
    @Test func testWritingBackTheSameQueryLeavesACollectionUnmodified() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)
        vm.searchText = "tempo"
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))

        vm.revertActiveCollection()
        vm.searchText = vm.searchText
        vm.sort = vm.sort
        vm.customDateEnd = vm.customDateEnd.addingTimeInterval(60)

        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    @Test func testEditsKeepCustomDateRangeCheckedAndChoosingItAgainAppliesTheRowsDates() {
        let vm = makeViewModel()
        let custom = dateMenuCheck(.customRange, of: vm)
        custom.wrappedValue = true
        let start = day(2026, 3, 1)
        let end = day(2026, 3, 31)

        vm.pickCustomDateStart(start)
        vm.setCustomDateEnd(end)

        #expect(vm.dateFilter == .custom(start: start, end: end))
        #expect(custom.wrappedValue)

        dateMenuCheck(.allTime, of: vm).wrappedValue = true
        #expect(vm.customDateRange == nil)
        custom.wrappedValue = true

        #expect(vm.dateFilter == .custom(start: start, end: end))
    }

    @Test func testOpeningACollectionThatStartsAfterTheRememberedEndKeepsTheDatesInOrder() {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())
        vm.customDateStart = day(2026, 1, 1)
        vm.customDateEnd = day(2026, 1, 31)
        let (_, collection) = openCollection(start: day(2026, 3, 1), in: vm)

        #expect(vm.customDateStart == day(2026, 3, 1))
        #expect(vm.customDateEnd == day(2026, 3, 1))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))

        dateMenuCheck(.customRange, of: vm).wrappedValue = false

        #expect(vm.dateFilter == .custom(start: day(2026, 3, 1), end: day(2026, 3, 1)))
    }

    @Test func testATrendsPeriodShowsItsLastDayInTheToPicker() throws {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())

        vm.applyTrendsPeriodFilter(start: day(2026, 9, 1), end: day(2026, 10, 1))

        let row = try #require(vm.customDateRange)
        #expect(row.start == day(2026, 9, 1))
        #expect(row.end == day(2026, 9, 30, hour: 23, minute: 59, second: 59))
    }

    @Test func testTheEditedRangeShowsRunsOnItsWholeFirstAndLastDays() async {
        let vm = makeViewModel()
        let dayBefore = makeWorkout(name: "Day before", start: day(2026, 2, 28, hour: 23, minute: 50))
        let firstDay = makeWorkout(name: "First day", start: day(2026, 3, 1, hour: 0, minute: 10))
        let lastDay = makeWorkout(name: "Last day", start: day(2026, 3, 31, hour: 23, minute: 30))
        let dayAfter = makeWorkout(name: "Day after", start: day(2026, 4, 1, hour: 0, minute: 30))
        vm.replaceLibrary(workouts: [dayBefore, firstDay, lastDay, dayAfter].summaries, favoriteIDs: [])
        vm.dateFilter = .custom(start: vm.customDateStart, end: vm.customDateEnd)

        vm.pickCustomDateStart(day(2026, 3, 1, hour: 12))
        vm.setCustomDateEnd(day(2026, 3, 31, hour: 9))

        await vm.queryTask?.value
        #expect(Set(vm.resultIDs) == [firstDay.id, lastDay.id])
    }
}
