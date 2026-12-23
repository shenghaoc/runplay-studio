import Foundation
import SwiftUI
import Testing
import RunPlayCore
@testable import RunPlayStudio

private nonisolated enum WorkoutLibraryDateFilterRows {
    static let all: [(filter: WorkoutLibraryDateFilter, row: WorkoutLibraryDateMenuChoice)] = [
        (.allTime, .allTime),
        (.last30Days, .last30Days),
        (.last90Days, .last90Days),
        (.currentCalendarYear, .currentCalendarYear),
        (.custom(
            start: Date(timeIntervalSince1970: 1_700_000_000),
            end: Date(timeIntervalSince1970: 1_702_000_000)
        ), .customRange),
    ]
}

/// The All Runs Filters menu's one-of-many rows: Date's presets and Custom
/// Date Range…, Tags' Any Tags and Untagged Only, and Route's Any Route and
/// Not on a Route. Which row is checked, and what choosing a row does.
@Suite struct WorkoutLibraryFilterMenuChoiceTests {
    private let pickerStart = Date(timeIntervalSince1970: 1_700_000_000)
    private let pickerEnd = Date(timeIntervalSince1970: 1_702_000_000)
    private let savedStart = Date(timeIntervalSince1970: 1_690_000_000)
    private let hills = UUID()

    // MARK: - Date

    private func checkedDateRows(for filter: WorkoutLibraryDateFilter) -> [WorkoutLibraryDateMenuChoice] {
        let range = (start: pickerStart, end: pickerEnd)
        return WorkoutLibraryDateMenuChoice.allCases.filter { choice in
            choice.menuCheck(filter: { filter }, customRange: { range }, setFilter: { _ in }).wrappedValue
        }
    }

    @Test(arguments: WorkoutLibraryDateFilterRows.all)
    func testEachDateFilterChecksOnlyItsOwnRow(filter: WorkoutLibraryDateFilter, row: WorkoutLibraryDateMenuChoice) {
        #expect(checkedDateRows(for: filter) == [row], "\(filter)")
    }

    @Test func testChoosingADatePresetAppliesItAndMovesTheCheck() {
        var filter = WorkoutLibraryDateFilter.allTime
        let range = (start: pickerStart, end: pickerEnd)
        let allTime = WorkoutLibraryDateMenuChoice.allTime.menuCheck(
            filter: { filter }, customRange: { range }, setFilter: { filter = $0 }
        )
        let last90Days = WorkoutLibraryDateMenuChoice.last90Days.menuCheck(
            filter: { filter }, customRange: { range }, setFilter: { filter = $0 }
        )
        #expect(allTime.wrappedValue)

        last90Days.wrappedValue = true

        #expect(filter == .last90Days)
        #expect(last90Days.wrappedValue)
        #expect(!allTime.wrappedValue)
    }

    @Test func testChoosingCustomDateRangeAppliesThePickersDatesWhenChosen() {
        var filter = WorkoutLibraryDateFilter.last30Days
        var range = (start: pickerStart, end: pickerEnd)
        let custom = WorkoutLibraryDateMenuChoice.customRange.menuCheck(
            filter: { filter }, customRange: { range }, setFilter: { filter = $0 }
        )
        let later = pickerEnd.addingTimeInterval(86_400)
        range.end = later

        custom.wrappedValue = true

        #expect(filter == .custom(start: pickerStart, end: later))
        #expect(custom.wrappedValue)
    }

    @Test func testChoosingTheCheckedDatePresetAppliesItAgain() {
        // A menu sends `false` when its checked Toggle row is chosen again.
        var filter = WorkoutLibraryDateFilter.last90Days
        var writes: [WorkoutLibraryDateFilter] = []
        let range = (start: pickerStart, end: pickerEnd)
        let last90Days = WorkoutLibraryDateMenuChoice.last90Days.menuCheck(
            filter: { filter },
            customRange: { range },
            setFilter: {
                writes.append($0)
                filter = $0
            }
        )

        last90Days.wrappedValue = false

        #expect(writes == [.last90Days], "the Button applied the preset again too")
        #expect(last90Days.wrappedValue)
    }

    @Test func testChoosingTheCheckedDateRowStillEditsAnOpenSmartCollection() {
        let collection = WorkoutSmartCollection(
            name: "Since spring",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(date: .custom(start: savedStart, end: nil))
            )
        )
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        vm.replaceLibrary(
            workouts: [],
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(smartCollections: [collection])
        )
        vm.openSmartCollection(id: collection.id)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
        // Wired as WorkoutLibraryView wires the Custom Date Range… row.
        let custom = WorkoutLibraryDateMenuChoice.customRange.menuCheck(
            filter: { vm.dateFilter },
            customRange: { (vm.customDateStart, vm.customDateEnd) },
            setFilter: { vm.dateFilter = $0 }
        )
        #expect(custom.wrappedValue)

        custom.wrappedValue = false

        // The collection's start fills the From picker; the To picker keeps
        // its own date, which now bounds the range.
        #expect(vm.dateFilter == .custom(start: savedStart, end: vm.customDateEnd))
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: true))
        #expect(custom.wrappedValue)
    }

    // MARK: - Tags

    @Test func testChoosingATagRowAppliesItsFilterEvenWhenChecked() {
        var filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills], match: .all)
        var writes: [WorkoutLibraryTagFilter] = []
        let setFilter: @MainActor (WorkoutLibraryTagFilter) -> Void = {
            writes.append($0)
            filter = $0
        }
        let anyTags = WorkoutLibraryTagMenuChoice.anyTags.menuCheck(filter: { filter }, setFilter: setFilter)
        let untaggedOnly = WorkoutLibraryTagMenuChoice.untaggedOnly.menuCheck(
            filter: { filter }, setFilter: setFilter
        )

        untaggedOnly.wrappedValue = true
        #expect(untaggedOnly.wrappedValue)
        #expect(!anyTags.wrappedValue)

        anyTags.wrappedValue = true
        anyTags.wrappedValue = false

        #expect(writes == [.untaggedOnly, .anyTags, .anyTags])
        #expect(anyTags.wrappedValue)
        #expect(!untaggedOnly.wrappedValue)
    }

    // MARK: - Route

    @Test func testChoosingARouteRowAppliesItsFilterEvenWhenChecked() {
        var filter = WorkoutLibraryRouteFilter.group(UUID())
        var writes: [WorkoutLibraryRouteFilter] = []
        let setFilter: @MainActor (WorkoutLibraryRouteFilter) -> Void = {
            writes.append($0)
            filter = $0
        }
        let anyRoute = WorkoutLibraryRouteMenuChoice.anyRoute.menuCheck(filter: { filter }, setFilter: setFilter)
        let ungroupedOnly = WorkoutLibraryRouteMenuChoice.ungroupedOnly.menuCheck(
            filter: { filter }, setFilter: setFilter
        )

        ungroupedOnly.wrappedValue = true
        ungroupedOnly.wrappedValue = false
        #expect(ungroupedOnly.wrappedValue)

        anyRoute.wrappedValue = true

        #expect(writes == [.ungroupedOnly, .ungroupedOnly, .anyRoute])
        #expect(anyRoute.wrappedValue)
        #expect(!ungroupedOnly.wrappedValue)
    }
}

@Suite struct WorkoutLibraryFilterMenuChoiceCaseTests {
    struct TagRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let checks: [(filter: WorkoutLibraryTagFilter, checked: [WorkoutLibraryTagMenuChoice])]
    }

    private static func checkedTagRows(for filter: WorkoutLibraryTagFilter) -> [WorkoutLibraryTagMenuChoice] {
        WorkoutLibraryTagMenuChoice.allCases.filter { choice in
            choice.menuCheck(filter: { filter }, setFilter: { _ in }).wrappedValue
        }
    }

    @Test(arguments: [
        TagRow(testDescription: "testAnyTagsAndUntaggedOnlyEachCheckOnlyTheirOwnFilter", checks: [
            (.anyTags, [.anyTags]),
            (.untaggedOnly, [.untaggedOnly]),
        ]),
        // The Match Any Selected and Match All Selected submenus mark them.
        TagRow(testDescription: "testNeitherTagRowIsCheckedWhileTagsAreSelected", checks: [
            (.selected(tagIDs: [UUID(), UUID()], match: .all), []),
        ]),
        // An empty selection restricts nothing, as Any Tags does.
        TagRow(testDescription: "testAnEmptyTagSelectionChecksAnyTags", checks: [
            (.selected(tagIDs: [], match: .all), [.anyTags]),
        ]),
    ])
    func tagRowChecksFollowTheFilter(_ row: TagRow) {
        for check in row.checks {
            #expect(Self.checkedTagRows(for: check.filter) == check.checked)
        }
    }

    struct RouteRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let checks: [(filter: WorkoutLibraryRouteFilter, checked: [WorkoutLibraryRouteMenuChoice])]
    }

    private static func checkedRouteRows(for filter: WorkoutLibraryRouteFilter) -> [WorkoutLibraryRouteMenuChoice] {
        WorkoutLibraryRouteMenuChoice.allCases.filter { choice in
            choice.menuCheck(filter: { filter }, setFilter: { _ in }).wrappedValue
        }
    }

    @Test(arguments: [
        RouteRow(testDescription: "testAnyRouteAndNotOnARouteEachCheckOnlyTheirOwnFilter", checks: [
            (.anyRoute, [.anyRoute]),
            (.ungroupedOnly, [.ungroupedOnly]),
        ]),
        // That route's own row is checked instead.
        RouteRow(testDescription: "testNeitherRouteRowIsCheckedWhileOneRouteIsTheFilter", checks: [
            (.group(UUID()), []),
        ]),
    ])
    func routeRowChecksFollowTheFilter(_ row: RouteRow) {
        for check in row.checks {
            #expect(Self.checkedRouteRows(for: check.filter) == check.checked)
        }
    }

    struct SubtitleRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let subtitle: @Sendable () -> String
        let expected: String
    }

    nonisolated private static let hills = WorkoutTag(name: "Hills")
    nonisolated private static let trail = WorkoutTag(name: "Trail")
    nonisolated private static let lakeRoute = UUID()
    nonisolated private static let english = Locale(identifier: "en")

    @Test(arguments: [
        SubtitleRow(testDescription: "testTheDateSubtitleNamesTheActiveRange",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.date(.custom(start: nil, end: nil)) },
                    expected: "Custom Date Range"),
        SubtitleRow(testDescription: "testMatchAllTagsListsTheTagsInTagOrderWithAnd",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.tags(
                        .selected(tagIDs: [trail.id, hills.id], match: .all), tags: [hills, trail], locale: english) },
                    expected: "Hills and Trail"),
        SubtitleRow(testDescription: "testMatchAnyTagsListsTheTagsWithOr",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.tags(
                        .selected(tagIDs: [hills.id, trail.id], match: .any), tags: [hills, trail], locale: english) },
                    expected: "Hills or Trail"),
        SubtitleRow(testDescription: "testASelectionOfDeletedTagsReadsAsAnyTags",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.tags(
                        .selected(tagIDs: [UUID()], match: .all), tags: [hills], locale: english) },
                    expected: "Any Tags"),
        SubtitleRow(testDescription: "testUntaggedOnlyNamesItself",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.tags(.untaggedOnly, tags: [], locale: english) },
                    expected: "Untagged Only"),
        SubtitleRow(testDescription: "testARouteFilterShowsTheRouteName",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.route(.group(lakeRoute)) { $0 == lakeRoute ? "Lake Loop" : nil } },
                    expected: "Lake Loop"),
        SubtitleRow(testDescription: "testAMissingRouteReadsAsAnyRoute",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.route(.group(UUID())) { _ in nil } },
                    expected: "Any Route"),
        SubtitleRow(testDescription: "testNotOnARouteNamesItself",
                    subtitle: { WorkoutLibraryFilterMenuSubtitle.route(.ungroupedOnly) { _ in nil } },
                    expected: "Not on a Route"),
    ])
    func filterMenuSubtitleShowsTheCurrentChoice(_ row: SubtitleRow) {
        #expect(row.subtitle() == row.expected)
    }
}
