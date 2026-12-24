import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ReplayStateTests {

    @Test func testInitClampsInvalidPlaybackValues() {
        let state = ReplayState(
            currentTime: -10,
            currentDistance: Double.nan,
            currentPointIndex: -4,
            playbackSpeed: 0,
            totalDuration: 300,
            totalDistance: 5_000
        )

        #expect(state.currentTime == 0)
        #expect(state.currentDistance == 0)
        #expect(state.currentPointIndex == 0)
        #expect(state.playbackSpeed == 1.0)
        #expect(state.progress == 0)
        #expect(state.distanceProgress == 0)
    }

    @Test func testInitClampsPositionToKnownTotals() {
        let state = ReplayState(
            currentTime: 400,
            currentDistance: 6_000,
            currentPointIndex: 3,
            playbackSpeed: 2,
            totalDuration: 300,
            totalDistance: 5_000
        )

        #expect(state.currentTime == 300)
        #expect(state.currentDistance == 5_000)
        #expect(state.currentPointIndex == 3)
        #expect(state.playbackSpeed == 2)
        #expect(state.progress == 1)
        #expect(state.distanceProgress == 1)
    }

    /// The scrubber names a run's length as the run's header does.
    @Test func testTimesShowHoursFromOneHour() {
        let state = ReplayState(currentTime: 65, totalDuration: 4_695)
        #expect(state.formattedCurrentTime == "1:05")
        #expect(state.formattedTotalDuration == "1:18:15")
    }

    @Test func testFormattedSpeedLabelsEverySpeedOption() {
        let speeds = PlaybackEngine.speedOptions

        // `%.1f` alone would label 0.25 "0.2×"; no label keeps a trailing zero.
        #expect(
            speeds.map { ReplayState.formattedSpeed($0) } == ["0.25×", "0.5×", "1×", "2×", "4×", "8×"]
        )
        // The speed pop-up's value and the speed-change announcement read the
        // state's label, which is the same function: one speed shows it.
        #expect(ReplayState(playbackSpeed: 0.25).formattedSpeed == "0.25×")
    }
}
