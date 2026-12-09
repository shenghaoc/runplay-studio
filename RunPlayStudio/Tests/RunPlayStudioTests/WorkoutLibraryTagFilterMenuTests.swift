import XCTest
import RunPlayCore
@testable import RunPlayStudio

/// The All Runs Tags filter's Match Any Selected and Match All Selected
/// submenus: which rows are checked, and what choosing a row does.
@MainActor
final class WorkoutLibraryTagFilterMenuTests: XCTestCase {
    private let hills = UUID()
    private let tempo = UUID()
    private let race = UUID()

    // MARK: - Check marks

    func testEachSubmenuChecksOnlyTheTagsSelectedUnderItsMatchMode() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills, tempo], match: .all)

        XCTAssertTrue(filter.selects(hills, match: .all))
        XCTAssertTrue(filter.selects(tempo, match: .all))
        XCTAssertFalse(filter.selects(race, match: .all))
        for tag in [hills, tempo, race] {
            XCTAssertFalse(filter.selects(tag, match: .any), "the other submenu checks nothing")
        }
    }

    func testNoTagIsCheckedWithoutATagSelection() {
        XCTAssertFalse(WorkoutLibraryTagFilter.anyTags.selects(hills, match: .any))
        XCTAssertFalse(WorkoutLibraryTagFilter.untaggedOnly.selects(hills, match: .all))
    }

    // MARK: - Choosing a tag

    func testChoosingTagsUnderOneMatchModeAddsAndRemovesThem() {
        var filter = WorkoutLibraryTagFilter.anyTags

        filter = filter.togglingTag(hills, match: .any)
        XCTAssertEqual(filter, .selected(tagIDs: [hills], match: .any))
        filter = filter.togglingTag(tempo, match: .any)
        XCTAssertEqual(filter, .selected(tagIDs: [hills, tempo], match: .any))
        filter = filter.togglingTag(hills, match: .any)
        XCTAssertEqual(filter, .selected(tagIDs: [tempo], match: .any))
    }

    func testRemovingTheLastSelectedTagClearsTheTagFilter() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [race], match: .all)

        XCTAssertEqual(filter.togglingTag(race, match: .all), .anyTags)
    }

    func testChoosingATagUnderTheOtherMatchModeRestartsTheSelection() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills, tempo], match: .any)

        XCTAssertEqual(filter.togglingTag(hills, match: .all), .selected(tagIDs: [hills], match: .all))
        XCTAssertEqual(filter.togglingTag(race, match: .all), .selected(tagIDs: [race], match: .all))
    }

    // MARK: - Toggle binding

    func testChoosingAnUncheckedRowAddsItsTagAndChoosingACheckedRowRemovesIt() {
        var filter = WorkoutLibraryTagFilter.anyTags
        let hillsRow = WorkoutLibraryTagFilter.menuCheck(
            for: hills, match: .any, filter: { filter }, setFilter: { filter = $0 }
        )
        let tempoRow = WorkoutLibraryTagFilter.menuCheck(
            for: tempo, match: .any, filter: { filter }, setFilter: { filter = $0 }
        )
        XCTAssertFalse(hillsRow.wrappedValue)

        hillsRow.wrappedValue = true
        tempoRow.wrappedValue = true

        XCTAssertEqual(filter, .selected(tagIDs: [hills, tempo], match: .any))
        XCTAssertTrue(hillsRow.wrappedValue)
        XCTAssertTrue(tempoRow.wrappedValue)

        // A menu sends `false` when its checked Toggle row is chosen again.
        hillsRow.wrappedValue = false

        XCTAssertEqual(filter, .selected(tagIDs: [tempo], match: .any))
        XCTAssertFalse(hillsRow.wrappedValue)
        XCTAssertTrue(tempoRow.wrappedValue)

        tempoRow.wrappedValue = false

        XCTAssertEqual(filter, .anyTags)
        XCTAssertFalse(tempoRow.wrappedValue)
    }

    func testAWriteThatMatchesTheCheckMarkLeavesTheFilterAlone() {
        var filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills], match: .any)
        var writes: [WorkoutLibraryTagFilter] = []
        let setFilter: @MainActor (WorkoutLibraryTagFilter) -> Void = {
            writes.append($0)
            filter = $0
        }
        let hillsRow = WorkoutLibraryTagFilter.menuCheck(
            for: hills, match: .any, filter: { filter }, setFilter: setFilter
        )
        let tempoRow = WorkoutLibraryTagFilter.menuCheck(
            for: tempo, match: .any, filter: { filter }, setFilter: setFilter
        )

        hillsRow.wrappedValue = true
        tempoRow.wrappedValue = false

        XCTAssertEqual(writes, [])
        XCTAssertEqual(filter, .selected(tagIDs: [hills], match: .any))
    }
}
