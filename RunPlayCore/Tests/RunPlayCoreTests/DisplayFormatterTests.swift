import Foundation
import Testing
@testable import RunPlayCore

@Suite struct DisplayFormatterTests {

    // MARK: - Duration

    @Test func testFormatDurationZeroReturnsValid() {
        #expect(DisplayFormatter.formatDuration(0) == "00:00")
    }

    @Test func testFormatDurationNormal() {
        #expect(DisplayFormatter.formatDuration(125) == "02:05")
        #expect(DisplayFormatter.formatDuration(3725) == "1:02:05")
    }

    /// Seconds round down, minutes run on above an hour in a pace, and only
    /// `formatDuration` pads the minutes.
    @Test(arguments: [
        (0, "00:00", "0:00", "--:--"),
        (0.99, "00:00", "0:00", "0:00"),
        (59.999, "00:59", "0:59", "0:59"),
        (60, "01:00", "1:00", "1:00"),
        (330.5, "05:30", "5:30", "5:30"),
        (3_599.999, "59:59", "59:59", "59:59"),
        (3_600, "1:00:00", "1:00:00", "60:00"),
        (36_061, "10:01:01", "10:01:01", "601:01"),
        (3_600_000, "1000:00:00", "1000:00:00", "60000:00"),
    ] as [(Double, String, String, String)])
    func testClockText(seconds: Double, duration: String, elapsed: String, pace: String) {
        #expect(DisplayFormatter.formatDuration(seconds) == duration)
        #expect(DisplayFormatter.formatElapsed(seconds) == elapsed)
        #expect(DisplayFormatter.formatPaceShort(seconds) == pace)
    }

    /// A difference rounds to the nearest second, half away from zero.
    @Test func testSignedDeltaClockText() {
        let english = Locale(identifier: "en_US")
        #expect(DisplayFormatter.formatSignedDurationDelta(59.5, locale: english) == "+1:00 slower")
        #expect(DisplayFormatter.formatSignedDurationDelta(-3_725.4, locale: english) == "-62:05 faster")
    }

    // MARK: - Elevation

    @Test func testFormatElevationDeltaNormal() {
        #expect(DisplayFormatter.formatElevationDelta(50) == "+50 m")
        #expect(DisplayFormatter.formatElevationDelta(-30) == "-30 m")
        #expect(DisplayFormatter.formatElevationDelta(nil) == "")
    }
}

@Suite struct DisplayFormatterCaseTests {
    /// One case: its name and each input with the text it formats to.
    struct Row: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let checks: [(input: Double?, expected: String)]

        init(_ name: String, _ checks: (input: Double?, expected: String)...) {
            testDescription = name
            self.checks = checks
        }
    }

    @Test(arguments: [
        Row("testFormatDurationNilReturnsFallback", (nil, "--:--")),
        Row("testFormatDurationNaNReturnsFallback", (Double.nan, "--:--")),
        Row("testFormatDurationNegativeReturnsFallback", (-10, "--:--")),
    ])
    func formatDuration(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatDuration(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatElapsedNormal", (65, "1:05"), (nil, "--:--")),
        Row("testFormatElapsedShowsHoursFromOneHour", (3_599, "59:59"), (3_600, "1:00:00"), (4_684, "1:18:04")),
        Row("testFormatElapsedNaNReturnsFallback", (Double.nan, "--:--")),
        Row("testFormatElapsedNegativeReturnsFallback", (-10, "--:--")),
    ])
    func formatElapsed(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatElapsed(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatPaceNilReturnsFallback", (nil, "--:-- /km")),
        Row("testFormatPaceNaNReturnsFallback", (Double.nan, "--:-- /km")),
        Row("testFormatPaceZeroReturnsFallback", (0, "--:-- /km")),
    ])
    func formatPace(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatPace(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatDistanceKmNilReturnsFallback", (nil, "--- km")),
        Row("testFormatDistanceKmNaNReturnsFallback", (Double.nan, "--- km")),
        Row("testFormatDistanceKmNegativeReturnsFallback", (-100, "--- km")),
    ])
    func formatDistanceKm(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatDistanceKm(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatDistanceMeters", (500, "500 m"), (1500, "1.5 km"), (nil, "---")),
        Row("testFormatDistanceNaNReturnsFallback", (Double.nan, "---")),
        Row("testFormatDistanceNegativeReturnsFallback", (-100, "---")),
    ])
    func formatDistance(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatDistance(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatElevationNilReturnsFallback", (nil, "--- m")),
        Row("testFormatElevationNaNReturnsFallback", (Double.nan, "--- m")),
    ])
    func formatElevation(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatElevation(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatHeartRateNilReturnsFallback", (nil, "--- bpm")),
        Row("testFormatHeartRateNaNReturnsFallback", (Double.nan, "--- bpm")),
    ])
    func formatHeartRate(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatHeartRate(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatSpeedNilReturnsFallback", (nil, "--- m/s")),
        Row("testFormatSpeedNaNReturnsFallback", (Double.nan, "--- m/s")),
        Row("testFormatSpeedNegativeReturnsFallback", (-1, "--- m/s")),
    ])
    func formatSpeed(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatSpeed(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        Row("testFormatCadenceNilReturnsFallback", (nil, "--- spm")),
        Row("testFormatCadenceNaNReturnsFallback", (Double.nan, "--- spm")),
    ])
    func formatCadence(_ row: Row) {
        for check in row.checks {
            #expect(DisplayFormatter.formatCadence(check.input) == check.expected)
        }
    }

    @Test(arguments: [
        ("testFormatNumberNaNReturnsEmpty", Double.nan, ""),
        ("testFormatNumberInteger", 42, "42"),
        ("testFormatNumberDecimal", 3.14, "3.14"),
    ] as [(String, Double, String)])
    func formatNumber(_ name: String, _ input: Double, _ expected: String) {
        #expect(DisplayFormatter.formatNumber(input) == expected)
    }
}
