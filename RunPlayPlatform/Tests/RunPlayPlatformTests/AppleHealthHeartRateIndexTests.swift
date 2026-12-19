import Foundation
import Testing
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// Direct tests of the import-time heart-rate index.
///
/// The parser's tests exercise the ceiling and the filtered second pass through
/// `parse(openStream:)`; these exercise the index on its own, so a regression in
/// the buffer is located rather than only observed through a whole document.
/// Every fixture here is invented; nothing is copied from a real export.
final class AppleHealthHeartRateIndexTests: XCTestCase {

    private func reading(
        at start: Int64,
        duration: UInt32 = 0,
        bpm: Double = 120
    ) -> AppleHealthHeartRateReading {
        AppleHealthHeartRateReading(
            startSeconds: start,
            durationSeconds: duration,
            beatsPerMinute: bpm
        )
    }

    private func window(from start: Int64, to end: Int64) -> AppleHealthWorkoutWindow {
        AppleHealthWorkoutWindow(
            startSeconds: start,
            endSeconds: end,
            activityType: "HKWorkoutActivityTypeRunning",
            utcOffsetSeconds: 0
        )
    }

    // MARK: - Retention and the ceiling

    func testCeilingReleasesTheBufferAndReportsIt() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 2)
        index.append(reading(at: 1))
        index.append(reading(at: 2))
        index.append(reading(at: 3))
        XCTAssertTrue(index.releasedByCeiling)
        XCTAssertEqual(index.retainedCount, 0)
        // Every offer is still counted, including the ones not retained.
        XCTAssertEqual(index.offeredCount, 3)
    }

    func testCeilingIsNotReportedWhenItIsExactlyReached() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 2)
        index.append(reading(at: 1))
        index.append(reading(at: 2))
        XCTAssertFalse(index.releasedByCeiling)
        XCTAssertEqual(index.retainedCount, 2)
        XCTAssertEqual(index.offeredCount, 2)
    }

    // MARK: - The filtered second pass

    func testFilteredPassRetainsOnlyInWindowReadings() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.beginFilteredPass(windows: [window(from: 100, to: 200)])
        index.append(reading(at: 50))    // before the window
        index.append(reading(at: 150))   // inside
        index.append(reading(at: 250))   // after the window
        XCTAssertEqual(index.retainedCount, 1)
        // Rejected offers are counted too: `offeredCount` is what the ceiling sees.
        XCTAssertEqual(index.offeredCount, 3)
    }

    func testFilteredPassRetainsAReadingThatSpansTheWindowStart() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.beginFilteredPass(windows: [window(from: 100, to: 200)])
        index.append(reading(at: 90, duration: 20))  // 90...110 overlaps 100
        XCTAssertEqual(index.retainedCount, 1)
    }

    func testFilteredPassWithNoWindowsRetainsNothing() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.beginFilteredPass(windows: [])
        index.append(reading(at: 150))
        XCTAssertEqual(index.retainedCount, 0)
        XCTAssertEqual(index.offeredCount, 1)
    }

    func testFilteredPassClearsTheEarlierCeilingSignal() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 1)
        index.append(reading(at: 1))
        index.append(reading(at: 2))
        XCTAssertTrue(index.releasedByCeiling)
        index.beginFilteredPass(windows: [window(from: 0, to: 10)])
        XCTAssertFalse(index.releasedByCeiling)
        XCTAssertEqual(index.offeredCount, 0)
        XCTAssertEqual(index.retainedCount, 0)
    }

    // MARK: - The finalized lookup

    func testFinalizeSortsByStartThenDuration() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 30, duration: 5, bpm: 3))
        index.append(reading(at: 10, duration: 9, bpm: 1))
        index.append(reading(at: 10, duration: 2, bpm: 2))
        let lookup = index.finalize()
        XCTAssertEqual(lookup.count, 3)
        XCTAssertEqual(
            lookup.allReadings,
            [
                reading(at: 10, duration: 2, bpm: 2),
                reading(at: 10, duration: 9, bpm: 1),
                reading(at: 30, duration: 5, bpm: 3),
            ]
        )
    }

    func testRangeQueryFindsAReadingThatStartedBeforeTheWindow() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 100, duration: 60, bpm: 140))
        index.append(reading(at: 300, duration: 0, bpm: 150))
        let lookup = index.finalize()
        // The 140 reading begins at 100 and reaches 160, so it overlaps 120...130
        // even though its start is before the query window.
        XCTAssertEqual(lookup.readings(inWindowStart: 120, end: 130).map(\.beatsPerMinute), [140])
    }

    func testRangeQueryExcludesAReadingThatEndsBeforeTheWindow() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 100, duration: 10, bpm: 140))
        let lookup = index.finalize()
        XCTAssertTrue(lookup.readings(inWindowStart: 200, end: 300).isEmpty)
    }

    func testRangeQueryOverAnEmptyIndexIsEmpty() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        let lookup = index.finalize()
        XCTAssertTrue(lookup.isEmpty)
        XCTAssertEqual(lookup.count, 0)
        XCTAssertTrue(lookup.readings(in: window(from: 0, to: 10)).isEmpty)
    }

    func testRangeQueryRejectsAReversedInterval() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 100))
        let lookup = index.finalize()
        XCTAssertTrue(lookup.readings(inWindowStart: 200, end: 100).isEmpty)
    }

    func testRangeQueryIncludesBothWindowBoundaries() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 100, duration: 0, bpm: 1))
        index.append(reading(at: 200, duration: 0, bpm: 2))
        let lookup = index.finalize()
        XCTAssertEqual(lookup.readings(inWindowStart: 100, end: 200).map(\.beatsPerMinute), [1, 2])
    }

    func testMaximumDurationTracksTheLongestRetainedReading() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        index.append(reading(at: 1, duration: 5))
        index.append(reading(at: 2, duration: 90))
        index.append(reading(at: 3, duration: 12))
        XCTAssertEqual(index.maximumDurationSeconds, 90)
    }

    func testMaximumDurationResetsWhenTheCeilingReleasesTheBuffer() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 1)
        index.append(reading(at: 1, duration: 90))
        index.append(reading(at: 2, duration: 0))
        XCTAssertTrue(index.releasedByCeiling)
        XCTAssertEqual(index.maximumDurationSeconds, 0)
    }

    // MARK: - Reading arithmetic

    func testEndSecondsSaturatesInsteadOfWrapping() {
        let reading = AppleHealthHeartRateReading(
            startSeconds: Int64.max - 1,
            durationSeconds: UInt32.max,
            beatsPerMinute: 120
        )
        XCTAssertEqual(reading.endSeconds, Int64.max)
    }

    func testEndSecondsIsTheStartPlusTheDuration() {
        XCTAssertEqual(reading(at: 1_000, duration: 120).endSeconds, 1_120)
    }

    // MARK: - Review fixes: the ceiling, ordering and the window filter

    func testReadingsAfterTheCeilingTripsAreCountedButNotRetained() {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 2)
        for second in 0..<3 { index.append(reading(at: Int64(second), duration: 1, bpm: 140)) }
        XCTAssertTrue(index.releasedByCeiling)
        XCTAssertEqual(index.retainedCount, 0)

        // Fewer than the ceiling, so a refilled buffer is not released again.
        for second in 3..<5 { index.append(reading(at: Int64(second), duration: 1, bpm: 140)) }
        XCTAssertEqual(index.retainedCount, 0, "readings after the trip must not refill the buffer")
        XCTAssertEqual(index.offeredCount, 5)
        XCTAssertEqual(index.finalize().count, 0)
    }

    func testFinalizeOrdersEqualSpansByRateWhateverTheInsertionOrder() {
        let low = reading(at: 10, duration: 5, bpm: 120)
        let high = reading(at: 10, duration: 5, bpm: 150)
        var highFirst = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        highFirst.append(high)
        highFirst.append(low)
        var lowFirst = AppleHealthHeartRateIndex(sampleCountCeiling: 10)
        lowFirst.append(low)
        lowFirst.append(high)

        XCTAssertEqual(highFirst.finalize().allReadings, [low, high])
        XCTAssertEqual(lowFirst.finalize().allReadings, [low, high])
    }

    /// The filtered pass keeps exactly the readings a scan over every window
    /// keeps. One labelled reading per boundary of the merged windows: a
    /// one-second gap between two windows, two windows that touch, a window
    /// nested in another, and a reversed window.
    func testFilteredPassKeepsWhatAScanOverEveryWindowKeeps() {
        let windows = [
            window(from: 1_000, to: 1_050),
            window(from: 1_052, to: 1_100),
            window(from: 1_200, to: 1_250),
            window(from: 1_250, to: 1_290),
            window(from: 1_400, to: 1_500),
            window(from: 1_420, to: 1_440),
            window(from: 2_300, to: 2_000),
        ]
        let rows: [(label: String, reading: AppleHealthHeartRateReading, kept: Bool)] = [
            ("one second before the first window", reading(at: 999), false),
            ("spans the end of the first window", reading(at: 1_045, duration: 10, bpm: 130), true),
            ("closed end of the first window", reading(at: 1_050), true),
            ("in the one-second gap", reading(at: 1_051), false),
            ("closed start of the second window", reading(at: 1_052), true),
            ("one second before two touching windows", reading(at: 1_199), false),
            ("where the two windows touch", reading(at: 1_250), true),
            ("one second after the touching windows", reading(at: 1_291), false),
            ("one second before the outer window", reading(at: 1_399), false),
            ("inside the outer window, after the nested one", reading(at: 1_470), true),
            ("one second after the outer window", reading(at: 1_501), false),
            ("spans the whole reversed window", reading(at: 1_900, duration: 500), true),
            ("between the reversed window's bounds", reading(at: 2_100), false),
        ]

        var index = AppleHealthHeartRateIndex(sampleCountCeiling: 100)
        index.beginFilteredPass(windows: windows)
        for row in rows { index.append(row.reading) }

        // The rows are in start order, so the kept ones are already sorted.
        XCTAssertEqual(index.finalize().allReadings, rows.filter(\.kept).map(\.reading))
        // Each row's verdict is the scan's own rule over every window.
        for row in rows {
            let scanKeeps = windows.contains {
                row.reading.startSeconds <= $0.endSeconds && row.reading.endSeconds >= $0.startSeconds
            }
            XCTAssertEqual(scanKeeps, row.kept, row.label)
        }
    }
}

@Suite struct AppleHealthHeartRateIndexCaseTests {
    struct CeilingRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let ceiling: Int
        /// Whether the former test also checked that nothing is retained.
        let checksRetainedCount: Bool
        /// Whether the former test also checked the clamped ceiling.
        let checksClampedCeiling: Bool
    }

    @Test(arguments: [
        CeilingRow(
            testDescription: "testZeroCeilingReleasesImmediately",
            ceiling: 0, checksRetainedCount: true, checksClampedCeiling: false
        ),
        // A negative ceiling is clamped to zero.
        CeilingRow(
            testDescription: "testNegativeCeilingIsClampedToZero",
            ceiling: -5, checksRetainedCount: false, checksClampedCeiling: true
        ),
    ])
    func zeroOrNegativeCeilingReleasesImmediately(_ row: CeilingRow) {
        var index = AppleHealthHeartRateIndex(sampleCountCeiling: row.ceiling)
        if row.checksClampedCeiling {
            #expect(index.sampleCountCeiling == 0)
        }
        index.append(AppleHealthHeartRateReading(startSeconds: 1, durationSeconds: 0, beatsPerMinute: 120))
        #expect(index.releasedByCeiling)
        if row.checksRetainedCount {
            #expect(index.retainedCount == 0)
        }
    }
}
