import Testing
@testable import RunPlayStudio

@MainActor
@Suite struct ReplaySpeedPickerTests {
    /// A replay tick makes a new picker value with a new closure. SwiftUI
    /// skips its layout only when that value is equal to the old one.
    @Test func testPickersWithTheSameSpeedAreEqual() {
        let first = ReplaySpeedPicker(speed: 2, setSpeed: { _ in })
        let second = ReplaySpeedPicker(speed: 2, setSpeed: { _ in })

        #expect(first == second)
    }

    @Test func testAChangedSpeedIsADifferentPicker() {
        let first = ReplaySpeedPicker(speed: 1, setSpeed: { _ in })
        let second = ReplaySpeedPicker(speed: 2, setSpeed: { _ in })

        #expect(first != second)
    }
}
