import Foundation
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The All Runs Tags filter's Match Any Selected and Match All Selected
/// submenus: which rows are checked, and what choosing a row does.
@Suite struct WorkoutLibraryTagFilterMenuTests {
    private let hills = UUID()
    private let tempo = UUID()
    private let race = UUID()

    // MARK: - Check marks

    @Test func testEachSubmenuChecksOnlyTheTagsSelectedUnderItsMatchMode() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills, tempo], match: .all)

        #expect(filter.selects(hills, match: .all))
        #expect(filter.selects(tempo, match: .all))
        #expect(!filter.selects(race, match: .all))
        for tag in [hills, tempo, race] {
            #expect(!filter.selects(tag, match: .any), "the other submenu checks nothing")
        }
    }

    @Test func testNoTagIsCheckedWithoutATagSelection() {
        #expect(!WorkoutLibraryTagFilter.anyTags.selects(hills, match: .any))
        #expect(!WorkoutLibraryTagFilter.untaggedOnly.selects(hills, match: .all))
    }

    // MARK: - Choosing a tag

    @Test func testChoosingTagsUnderOneMatchModeAddsAndRemovesThem() {
        var filter = WorkoutLibraryTagFilter.anyTags

        filter = filter.togglingTag(hills, match: .any)
        #expect(filter == .selected(tagIDs: [hills], match: .any))
        filter = filter.togglingTag(tempo, match: .any)
        #expect(filter == .selected(tagIDs: [hills, tempo], match: .any))
        filter = filter.togglingTag(hills, match: .any)
        #expect(filter == .selected(tagIDs: [tempo], match: .any))
    }

    @Test func testRemovingTheLastSelectedTagClearsTheTagFilter() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [race], match: .all)

        #expect(filter.togglingTag(race, match: .all) == .anyTags)
    }

    @Test func testChoosingATagUnderTheOtherMatchModeRestartsTheSelection() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [hills, tempo], match: .any)

        #expect(filter.togglingTag(hills, match: .all) == .selected(tagIDs: [hills], match: .all))
        #expect(filter.togglingTag(race, match: .all) == .selected(tagIDs: [race], match: .all))
    }

    // MARK: - Toggle binding

    @Test func testChoosingAnUncheckedRowAddsItsTagAndChoosingACheckedRowRemovesIt() {
        var filter = WorkoutLibraryTagFilter.anyTags
        let hillsRow = WorkoutLibraryTagFilter.menuCheck(
            for: hills, match: .any, filter: { filter }, setFilter: { filter = $0 }
        )
        let tempoRow = WorkoutLibraryTagFilter.menuCheck(
            for: tempo, match: .any, filter: { filter }, setFilter: { filter = $0 }
        )
        #expect(!hillsRow.wrappedValue)

        hillsRow.wrappedValue = true
        tempoRow.wrappedValue = true

        #expect(filter == .selected(tagIDs: [hills, tempo], match: .any))
        #expect(hillsRow.wrappedValue)
        #expect(tempoRow.wrappedValue)

        // A menu sends `false` when its checked Toggle row is chosen again.
        hillsRow.wrappedValue = false

        #expect(filter == .selected(tagIDs: [tempo], match: .any))
        #expect(!hillsRow.wrappedValue)
        #expect(tempoRow.wrappedValue)

        tempoRow.wrappedValue = false

        #expect(filter == .anyTags)
        #expect(!tempoRow.wrappedValue)
    }

    @Test func testAWriteThatMatchesTheCheckMarkLeavesTheFilterAlone() {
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

        #expect(writes == [])
        #expect(filter == .selected(tagIDs: [hills], match: .any))
    }
}
