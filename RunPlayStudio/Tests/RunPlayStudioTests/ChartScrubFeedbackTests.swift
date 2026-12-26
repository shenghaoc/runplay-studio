import Testing
@testable import RunPlayStudio

@Suite struct ChartScrubFeedbackTests {
    private func event(from previous: Double?, to current: Double, total: Double = 10_000) -> ChartScrubFeedback? {
        ChartScrubFeedback.event(from: previous, to: current, totalDistanceMeters: total)
    }

    @Test func testCrossingAKilometreGivesFeedbackInBothDirections() {
        #expect(event(from: 990, to: 1_010) == .kilometre)
        #expect(event(from: 1_010, to: 990) == .kilometre)
        #expect(event(from: 2_999, to: 5_200) == .kilometre)
    }

    @Test func testMovingInsideAKilometreGivesNone() {
        #expect(event(from: 1_010, to: 1_990) == nil)
        #expect(event(from: 10, to: 990) == nil)
    }

    /// The first position of a drag is where the pointer went down: it is not
    /// a move, also when replay was at another kilometre.
    @Test func testTheFirstPositionOfADragGivesNone() {
        #expect(event(from: nil, to: 4_500) == nil)
        #expect(event(from: nil, to: 0) == nil)
    }

    @Test func testStoppingAtTheStartOrTheFinishSnaps() {
        #expect(event(from: 300, to: 0) == .snap)
        #expect(event(from: 9_800, to: 10_000) == .snap)
    }

    /// A drag that stays at an end gives the snap once, not on every event.
    @Test func testStayingAtAnEndGivesNone() {
        #expect(event(from: 0, to: 0) == nil)
        #expect(event(from: 10_000, to: 10_000) == nil)
        #expect(event(from: 500, to: 500) == nil)
    }

    @Test func testARunWithoutDistanceGivesNone() {
        #expect(event(from: 0, to: 0, total: 0) == nil)
        #expect(event(from: 10, to: .nan) == nil)
    }
}
