import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Staged editing of a watch folder's default tag (#183).
@Suite struct DefaultTagDraftTests {

    @Test func testTypingDoesNotChangeTheCommittedTag() {
        var draft = DefaultTagDraft(committed: "watch")
        draft.text = "wat"
        #expect(draft.committed == "watch")
        #expect(draft.pendingCommit == "wat", "the edit waits for a commit; nothing is stored yet")
    }

    @Test func testCommitNormalisesAndReturnsTheValueToPersist() {
        var draft = DefaultTagDraft(committed: "watch")
        draft.text = "\t  Garmin \n"
        #expect(draft.commit() == "Garmin")
        #expect(draft.committed == "Garmin")
        #expect(draft.text == "Garmin", "the field shows what was stored")
    }

    @Test func testCommitWithoutAChangeWritesNothing() {
        var draft = DefaultTagDraft(committed: "watch")
        draft.text = "  watch "
        #expect(draft.commit() == nil, "an edit that normalises to the stored tag is not persisted again")
    }

    @Test func testDiscardRestoresTheCommittedTag() {
        var draft = DefaultTagDraft(committed: "watch")
        draft.text = "oops"
        draft.discard()
        #expect(draft.text == "watch")
        #expect(draft.commit() == nil)
        #expect(draft.committed == "watch")
    }

    @Test func testAnExternalChangeUpdatesAnUntouchedDraft() {
        var draft = DefaultTagDraft(committed: "watch")
        draft.committedExternally("other")
        #expect(draft.text == "other")
    }

    @Test func testEscapeLeavesAnUnnormalisedStoredTagAlone() {
        // An older build stored input unchanged, so a tag can carry whitespace.
        var draft = DefaultTagDraft(committed: "  Garmin  ")
        draft.text = "oops"
        draft.discard()
        #expect(draft.commit() == nil, "the focus loss that Escape causes must not rewrite the stored tag")
        #expect(draft.committed == "  Garmin  ")
        #expect(draft.text == "  Garmin  ")
    }
}
