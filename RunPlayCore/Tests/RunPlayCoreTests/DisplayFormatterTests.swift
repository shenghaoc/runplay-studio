import Testing
import XCTest
@testable import RunPlayCore

final class DisplayFormatterTests: XCTestCase {

    // MARK: - Duration

    func testFormatDurationZeroReturnsValid() {
        XCTAssertEqual(DisplayFormatter.formatDuration(0), "00:00")
    }

    func testFormatDurationNormal() {
        XCTAssertEqual(DisplayFormatter.formatDuration(125), "02:05")
        XCTAssertEqual(DisplayFormatter.formatDuration(3725), "1:02:05")
    }

    // MARK: - Pace

    func testFormatPaceNormal() {
        XCTAssertEqual(DisplayFormatter.formatPace(300), "5:00 /km")
        XCTAssertEqual(DisplayFormatter.formatPace(245), "4:05 /km")
    }

    // MARK: - Distance

    func testFormatDistanceKmNormal() {
        XCTAssertEqual(DisplayFormatter.formatDistanceKm(5432), "5.43 km")
    }

    // MARK: - Elevation

    func testFormatElevationDeltaNormal() {
        XCTAssertEqual(DisplayFormatter.formatElevationDelta(50), "+50 m")
        XCTAssertEqual(DisplayFormatter.formatElevationDelta(-30), "-30 m")
        XCTAssertEqual(DisplayFormatter.formatElevationDelta(nil), "")
    }

    // MARK: - Heart Rate

    func testFormatHeartRateNormal() {
        XCTAssertEqual(DisplayFormatter.formatHeartRate(145.7), "146 bpm")
    }
}

@Suite struct DisplayFormatterCaseTests {
    /// One former test: its name and each input with the text it formats to.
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
