import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The All Runs search field shows the Tags filter's selection as tokens.
@Suite struct LibrarySearchTokenTests {
    nonisolated private static let hills = WorkoutTag(name: "Hills")
    nonisolated private static let race = WorkoutTag(name: "Race")
    nonisolated private static let trail = WorkoutTag(name: "Trail")
    nonisolated private static let tags = [hills, race, trail]

    @Test func testSelectedTagsAreTokensInLibraryOrder() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [Self.trail.id, Self.hills.id], match: .all)

        #expect(filter.tokenTags(from: Self.tags) == [Self.hills, Self.trail])
        #expect(filter.suggestedTokenTags(from: Self.tags) == [Self.race])
    }

    @Test func testAnyTagsAndUntaggedOnlyHaveNoToken() {
        #expect(WorkoutLibraryTagFilter.anyTags.tokenTags(from: Self.tags).isEmpty)
        #expect(WorkoutLibraryTagFilter.untaggedOnly.tokenTags(from: Self.tags).isEmpty)
        #expect(WorkoutLibraryTagFilter.anyTags.suggestedTokenTags(from: Self.tags) == Self.tags)
    }

    /// A tag that was deleted has no token, though a saved filter can name it.
    @Test func testADeletedTagHasNoToken() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [UUID(), Self.race.id], match: .any)

        #expect(filter.tokenTags(from: Self.tags) == [Self.race])
    }

    @Test func testAFirstTokenStartsASelectionWithMatchAny() {
        #expect(
            WorkoutLibraryTagFilter.anyTags.settingTokenTags([Self.race])
                == .selected(tagIDs: [Self.race.id], match: .any)
        )
        #expect(
            WorkoutLibraryTagFilter.untaggedOnly.settingTokenTags([Self.race])
                == .selected(tagIDs: [Self.race.id], match: .any)
        )
    }

    @Test func testTokensKeepTheMatchModeOfTheSelection() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [Self.race.id], match: .all)

        #expect(
            filter.settingTokenTags([Self.race, Self.hills])
                == .selected(tagIDs: [Self.race.id, Self.hills.id], match: .all)
        )
    }

    @Test func testRemovingTheLastTokenEndsTheSelection() {
        let filter = WorkoutLibraryTagFilter.selected(tagIDs: [Self.race.id], match: .all)

        #expect(filter.settingTokenTags([]) == .anyTags)
    }

    /// The field writes an empty token list while it has none. That must
    /// not end Untagged Only, which has no token.
    @Test func testAnEmptyTokenListLeavesUntaggedOnly() {
        #expect(WorkoutLibraryTagFilter.untaggedOnly.settingTokenTags([]) == .untaggedOnly)
        #expect(WorkoutLibraryTagFilter.anyTags.settingTokenTags([]) == .anyTags)
    }
}
