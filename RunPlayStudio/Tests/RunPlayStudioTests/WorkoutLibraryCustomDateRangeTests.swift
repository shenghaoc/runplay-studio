import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The From and To row that edits a custom All Runs date range: which bounds
/// are on, what each picker shows and offers, what an edit applies, and how
/// the view model applies it.
@MainActor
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
    private let rememberedStart = WorkoutLibraryCustomDateRangeTests.day(2026, 9, 1, hour: 9)
    private let rememberedEnd = WorkoutLibraryCustomDateRangeTests.day(2026, 9, 30, hour: 18)

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        Self.day(year, month, day, hour: hour, minute: minute, second: second)
    }

    private func range(start: Date?, end: Date?, calendar: Calendar = utc) -> WorkoutLibraryCustomDateRange {
        WorkoutLibraryCustomDateRange(
            filter: .custom(start: start, end: end),
            rememberedStart: rememberedStart,
            rememberedEnd: rememberedEnd,
            calendar: calendar
        )!
    }

    // MARK: - Which bounds are on

    @Test func testATwoSidedRangeShowsBothBoundsOnAtTheirOwnDates() {
        let start = day(2026, 10, 1)
        let end = day(2026, 10, 14)
        let range = range(start: start, end: end)

        #expect(range.includes(.start))
        #expect(range.includes(.end))
        #expect(range.pickerDate(for: .start) == start)
        #expect(range.pickerDate(for: .end) == end)
        #expect(range.canExclude(.start))
        #expect(range.canExclude(.end))
        #expect(range.filter == .custom(start: start, end: end))
    }

    @Test func testAOneSidedRangeShowsItsOpenSideOffAtTheRememberedDate() {
        let start = day(2022, 1, 1)
        let range = range(start: start, end: nil)

        #expect(range.includes(.start))
        #expect(!range.includes(.end))
        #expect(range.pickerDate(for: .start) == start)
        #expect(range.pickerDate(for: .end) == rememberedEnd)
        #expect(range.filter == .custom(start: start, end: nil))
    }

    @Test func testAnOpenSideNeverShowsADateOnTheWrongSideOfTheOtherBound() {
        // The remembered end, 30 September, is before this range starts, and
        // the remembered start, 1 September, is after the other one ends.
        let openEnd = range(start: day(2026, 11, 5, hour: 12), end: nil)
        let openStart = range(start: nil, end: day(2026, 8, 1, hour: 12))

        #expect(openEnd.pickerDate(for: .end) == day(2026, 11, 5))
        #expect(openStart.pickerDate(for: .start) == day(2026, 8, 1, hour: 23, minute: 59, second: 59))
    }

    // MARK: - Picking a date

    @Test func testPickingTheStartOfAnOpenEndedRangeKeepsItsEndOpen() {
        var range = range(start: day(2022, 1, 1), end: nil)
        let picked = day(2023, 3, 1)

        range.pick(picked, for: .start)

        #expect(range.filter == .custom(start: picked, end: nil))
        #expect(range.rememberedStart == picked)
        #expect(range.rememberedEnd == rememberedEnd)
    }

    @Test func testPickingTheEndOfAnOpenStartedRangeKeepsItsStartOpen() {
        var range = range(start: nil, end: day(2026, 9, 30, hour: 20))
        let picked = day(2026, 10, 31)

        range.pick(picked, for: .end)

        #expect(range.filter == .custom(start: nil, end: picked))
        #expect(range.rememberedEnd == picked)
        #expect(range.rememberedStart == rememberedStart)
    }

    @Test func testPickingAStartAfterTheOpenEndsDateMovesThatDateToo() {
        var range = range(start: day(2026, 3, 1), end: day(2026, 3, 31))
        range.setIncluded(false, for: .end)

        range.pick(day(2026, 6, 1, hour: 9), for: .start)

        #expect(range.filter == .custom(start: day(2026, 6, 1, hour: 9), end: nil))
        #expect(range.rememberedEnd == day(2026, 6, 1))
        #expect(range.pickerDate(for: .end) == day(2026, 6, 1))
    }

    @Test func testPickingAnEndBeforeTheOpenStartsDateMovesThatDateToo() {
        var range = range(start: day(2026, 3, 1), end: day(2026, 3, 31))
        range.setIncluded(false, for: .start)

        range.pick(day(2026, 2, 10, hour: 9), for: .end)

        #expect(range.filter == .custom(start: nil, end: day(2026, 2, 10, hour: 9)))
        #expect(range.rememberedStart == day(2026, 2, 10, hour: 23, minute: 59, second: 59))
    }

    @Test func testARangeMayStartAndEndOnTheSameDay() {
        // The query compares days, so a start later in the day than the
        // end's time of day still includes that whole day.
        var range = range(start: day(2026, 10, 1, hour: 8), end: day(2026, 10, 14, hour: 7))
        let sameDayEvening = day(2026, 10, 14, hour: 20)

        range.pick(sameDayEvening, for: .start)

        #expect(range.filter == .custom(start: sameDayEvening, end: day(2026, 10, 14, hour: 7)))
    }

    @Test func testAnEndPickedBeforeTheStartDayIsClampedToTheStartDay() {
        var range = range(start: day(2026, 10, 10, hour: 15), end: day(2026, 10, 20))

        range.pick(day(2026, 10, 3), for: .end)

        #expect(range.end == day(2026, 10, 10))
        #expect(range.start == day(2026, 10, 10, hour: 15))
    }

    // MARK: - Turning a bound on or off

    @Test func testTurningABoundOnAppliesTheDateItsPickerShows() {
        var range = range(start: day(2026, 8, 1), end: nil)
        var late = self.range(start: day(2026, 11, 5, hour: 12), end: nil)
        let lateShown = late.pickerDate(for: .end)

        range.setIncluded(true, for: .end)
        late.setIncluded(true, for: .end)

        #expect(range.filter == .custom(start: day(2026, 8, 1), end: rememberedEnd))
        #expect(late.end == lateShown)
        #expect(late.end == day(2026, 11, 5))
    }

    @Test func testTurningABoundOffOpensThatSideAndKeepsShowingItsDate() {
        let start = day(2026, 10, 1)
        let end = day(2026, 10, 14)
        var range = range(start: start, end: end)

        range.setIncluded(false, for: .end)

        #expect(range.filter == .custom(start: start, end: nil))
        #expect(range.pickerDate(for: .end) == end, "the disabled picker keeps the date")
        #expect(!range.canExclude(.start))

        range.setIncluded(true, for: .end)

        #expect(range.filter == .custom(start: start, end: end))
    }

    @Test func testARangeWithNeitherBoundCanTurnEitherOn() {
        var range = range(start: nil, end: nil)
        #expect(!range.includes(.start))
        #expect(!range.includes(.end))

        range.setIncluded(true, for: .start)

        #expect(range.filter == .custom(start: rememberedStart, end: nil))
    }

    // MARK: - What each picker offers

    @Test func testAPickerOffersEveryDateWhileTheOtherBoundIsOpen() {
        let everyDate = Date.distantPast...Date.distantFuture

        #expect(range(start: day(2022, 1, 1), end: nil).selectableDates(for: .start) == everyDate)
        #expect(range(start: nil, end: day(2026, 12, 1)).selectableDates(for: .end) == everyDate)
    }

    @Test func testAPickerStopsAtTheOtherBoundsDay() {
        let range = range(start: day(2026, 10, 1, hour: 8), end: day(2026, 10, 14, hour: 7))

        #expect(
            range.selectableDates(for: .start) == (Date.distantPast...day(2026, 10, 14, hour: 23, minute: 59, second: 59))
        )
        #expect(range.selectableDates(for: .end) == (day(2026, 10, 1)...Date.distantFuture))
    }

    @Test func testAPickerAlwaysOffersTheStoredDateAndAnEditEndsTheInversion() {
        // A stored range that ends before it starts is shown as stored.
        let inverted = range(start: day(2026, 10, 20), end: day(2026, 10, 10))
        #expect(inverted.selectableDates(for: .start).contains(day(2026, 10, 20)))
        #expect(inverted.selectableDates(for: .end).contains(day(2026, 10, 10)))

        var edited = inverted
        edited.pick(day(2026, 10, 18), for: .start)

        #expect(edited.start == day(2026, 10, 10, hour: 23, minute: 59, second: 59))
        #expect(edited.end == day(2026, 10, 10))
    }

    @Test func testDatesBeyondTheFarPastAndFutureKeepEveryRangeInOrder() {
        // A hand-edited manifest can hold dates outside distantPast and
        // distantFuture; an inverted ClosedRange would trap.
        let farFuture = Date.distantFuture.addingTimeInterval(1_000 * 365 * 86_400)
        let farPast = Date.distantPast.addingTimeInterval(-365 * 86_400)
        var late = range(start: farFuture, end: nil)
        let early = range(start: nil, end: farPast)

        #expect(late.selectableDates(for: .start).contains(farFuture))
        #expect(late.selectableDates(for: .end).contains(late.pickerDate(for: .end)))
        #expect(early.selectableDates(for: .start).contains(early.pickerDate(for: .start)))
        #expect(early.selectableDates(for: .end).contains(farPast))

        late.setIncluded(true, for: .end)

        #expect(late.end == utc.startOfDay(for: farFuture))
    }

    @Test func testTheEndDayFollowsTheCalendarAcrossADaylightSavingChange() {
        // Clocks in New York go back on 1 November 2026, a 25-hour day.
        let newYork = Self.calendar("America/New_York")
        let end = Self.day(2026, 11, 1, hour: 9, calendar: newYork)
        let range = range(start: Self.day(2026, 10, 1, calendar: newYork), end: end, calendar: newYork)

        let lastStart = range.selectableDates(for: .start).upperBound

        #expect(lastStart.addingTimeInterval(1) == Self.day(2026, 11, 2, calendar: newYork))
        #expect(newYork.startOfDay(for: lastStart) == newYork.startOfDay(for: end))
    }

    @Test func testTheEndDayStaysOnItsDayWhenTheDayStartsAtOneInTheMorning() {
        // Chile skips midnight on 6 September 2026, so that day starts at
        // 01:00 and the next one at 00:00.
        let santiago = Self.calendar("America/Santiago")
        let end = Self.day(2026, 9, 6, hour: 12, calendar: santiago)
        var range = range(start: Self.day(2026, 9, 1, hour: 12, calendar: santiago), end: end, calendar: santiago)

        let lastStart = range.selectableDates(for: .start).upperBound
        range.pick(Self.day(2026, 9, 7, minute: 30, calendar: santiago), for: .start)

        #expect(lastStart.addingTimeInterval(1) == Self.day(2026, 9, 7, calendar: santiago))
        #expect(range.start.map(santiago.startOfDay(for:)) == santiago.startOfDay(for: end))
    }

    // MARK: - Query semantics

    @Test func testTheQueryLeavesTheOpenSideOfAnEditedRangeUnbounded() {
        var range = range(start: day(2022, 1, 1), end: nil)

        range.pick(day(2023, 6, 1, hour: 12), for: .start)
        let bounds = WorkoutLibraryQueryService.resolveDateBounds(
            filter: range.filter,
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

    @Test func testOpeningAOneSidedCollectionShowsItsOpenSideOffWithoutModifyingIt() throws {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)

        let row = try #require(vm.customDateRange)

        #expect(row.includes(.start))
        #expect(!row.includes(.end))
        #expect(row.pickerDate(for: .start) == savedStart)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    @Test func testEditingTheStartOfAOneSidedCollectionKeepsItsEndOpenUntilReverted() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)
        let newStart = day(2023, 6, 1)

        vm.pickCustomDate(newStart, for: .start)

        #expect(vm.dateFilter == .custom(start: newStart, end: nil))
        #expect(vm.currentSavedQuery().filter.date == .custom(start: newStart, end: nil))
        #expect(vm.customDateStart == newStart)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))

        vm.revertActiveCollection()

        #expect(vm.dateFilter == .custom(start: savedStart, end: nil))
        #expect(vm.customDateRange?.pickerDate(for: .start) == savedStart)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    @Test func testTurningOnTheOpenSideOfACollectionRangeAppliesTheRememberedDate() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)
        let rememberedEnd = vm.customDateEnd

        vm.setCustomDateBound(.end, isIncluded: true)

        #expect(vm.dateFilter == .custom(start: savedStart, end: rememberedEnd))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))
    }

    @Test func testAnEditThatChangesNothingLeavesACollectionUnmodified() {
        let savedStart = day(2022, 1, 1)
        let (vm, collection) = openCollection(start: savedStart)

        vm.pickCustomDate(savedStart, for: .start)
        vm.setCustomDateBound(.start, isIncluded: false)
        vm.setCustomDateBound(.end, isIncluded: false)

        #expect(vm.dateFilter == .custom(start: savedStart, end: nil))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    /// A view model whose remembered custom dates do not depend on today.
    private func makeViewModel() -> WorkoutLibraryViewModel {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())
        vm.customDateStart = day(2026, 1, 1)
        vm.customDateEnd = day(2026, 12, 31)
        return vm
    }

    @Test func testDateMenuCannotReapplyAReversedPairAfterEitherCheckboxIsTurnedOff() {
        let early = day(2026, 10, 3, hour: 7)
        let late = day(2026, 10, 20, hour: 15)
        for bound in WorkoutLibraryCustomDateRange.Bound.allCases {
            let vm = makeViewModel()
            vm.dateFilter = .custom(start: late, end: early)
            vm.setCustomDateBound(bound, isIncluded: false)
            let expected: WorkoutLibraryDateFilter
            switch bound {
            case .start:
                #expect(vm.dateFilter == .custom(start: nil, end: early))
                expected = .custom(start: day(2026, 10, 3, hour: 23, minute: 59, second: 59), end: early)
            case .end:
                #expect(vm.dateFilter == .custom(start: late, end: nil))
                expected = .custom(start: late, end: day(2026, 10, 20))
            }
            dateMenuCheck(.last30Days, of: vm).wrappedValue = true
            #expect(vm.dateFilter == .last30Days)
            dateMenuCheck(.customRange, of: vm).wrappedValue = true
            #expect(vm.dateFilter == expected, "reapplying the range after disabling \(bound)")
        }
    }

    @Test func testEditsKeepCustomDateRangeCheckedAndChoosingItAgainAppliesTheRowsDates() {
        let vm = makeViewModel()
        let custom = dateMenuCheck(.customRange, of: vm)
        custom.wrappedValue = true
        let start = day(2026, 3, 1)
        let end = day(2026, 3, 31)

        vm.pickCustomDate(start, for: .start)
        vm.pickCustomDate(end, for: .end)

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

    @Test func testRestoringAOneSidedManualRangeKeepsTheDatesInOrder() {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())
        vm.customDateStart = day(2026, 1, 1)
        vm.customDateEnd = day(2026, 1, 31)

        vm.restoreSessionState(
            manualQuery: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(date: .custom(start: day(2026, 3, 1), end: nil))
            ),
            activeSmartCollectionID: nil,
            activeSmartCollectionModified: false,
            modifiedWorkingQuery: nil
        )

        #expect(vm.dateFilter == .custom(start: day(2026, 3, 1), end: nil))
        #expect(vm.customDateEnd == day(2026, 3, 1))
    }

    @Test func testATrendsPeriodShowsItsLastDayInTheToPicker() throws {
        let vm = WorkoutLibraryViewModel(calendar: utc, announcementPolicy: .silent())

        vm.applyTrendsPeriodFilter(start: day(2026, 9, 1), end: day(2026, 10, 1))

        let row = try #require(vm.customDateRange)
        #expect(row.pickerDate(for: .start) == day(2026, 9, 1))
        #expect(row.pickerDate(for: .end) == day(2026, 9, 30, hour: 23, minute: 59, second: 59))
    }

    @Test func testTheEditedRangeShowsRunsOnItsWholeFirstAndLastDays() async {
        let vm = makeViewModel()
        let dayBefore = makeWorkout(name: "Day before", start: day(2026, 2, 28, hour: 23, minute: 50))
        let firstDay = makeWorkout(name: "First day", start: day(2026, 3, 1, hour: 0, minute: 10))
        let lastDay = makeWorkout(name: "Last day", start: day(2026, 3, 31, hour: 23, minute: 30))
        let dayAfter = makeWorkout(name: "Day after", start: day(2026, 4, 1, hour: 0, minute: 30))
        vm.replaceLibrary(workouts: [dayBefore, firstDay, lastDay, dayAfter].summaries, favoriteIDs: [])
        vm.dateFilter = .custom(start: vm.customDateStart, end: vm.customDateEnd)

        vm.pickCustomDate(day(2026, 3, 1, hour: 12), for: .start)
        vm.pickCustomDate(day(2026, 3, 31, hour: 9), for: .end)

        for _ in 0..<200 {
            if vm.loadState == .ready, vm.filteredCount == 2 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(Set(vm.resultIDs) == [firstDay.id, lastDay.id])
    }
}
