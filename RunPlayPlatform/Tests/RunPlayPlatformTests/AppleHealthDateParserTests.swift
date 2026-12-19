import Foundation
import Testing
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// Covers ``AppleHealthDateParser``: the fixed-width `yyyy-MM-dd HH:mm:ss ±hhmm`
/// format Apple Health writes.
///
/// The parser is pure integer arithmetic, so every expected value here is a
/// literal that holds identically on macOS and Linux. Several tests cross-check
/// against `DateFormatter` with `en_US_POSIX`, which is an independent
/// implementation of the same calendar — agreement between the two is the
/// evidence that the hand-rolled civil-date math is right, not just stable.
final class AppleHealthDateParserTests: XCTestCase {

    // MARK: - The offset is what trends needs, not just the instant

    func testSameInstantDifferentOffsetsBucketToDifferentLocalDays() {
        // One instant seen from two zones: 2026-08-31 17:00:00 UTC. In +0800 it
        // is already 1 September; in -0500 it is still 31 August. Trends must
        // place each on its own local date, which requires keeping the offset —
        // the instant alone cannot recover it.
        let east = AppleHealthDateParser.parse("2026-09-01 01:00:00 +0800")
        let west = AppleHealthDateParser.parse("2026-08-31 12:00:00 -0500")
        XCTAssertNotNil(east)
        XCTAssertNotNil(west)

        // Same instant.
        XCTAssertEqual(
            east!.date.timeIntervalSince1970,
            west!.date.timeIntervalSince1970,
            accuracy: 0
        )
        XCTAssertEqual(east!.date.timeIntervalSince1970, 1_788_195_600, accuracy: 0)
        // Different local civil dates.
        XCTAssertEqual(east!.year, 2026)
        XCTAssertEqual(east!.month, 9)
        XCTAssertEqual(east!.day, 1)
        XCTAssertEqual(west!.year, 2026)
        XCTAssertEqual(west!.month, 8)
        XCTAssertEqual(west!.day, 31)

        // And the bucketing zone trends builds from each differs.
        let fallback = TimeZone(secondsFromGMT: 0)!
        let eastZone = WorkoutTrendsAggregator.bucketingTimeZone(
            recordedUTCOffsetSeconds: east!.utcOffsetSeconds,
            fallback: fallback
        )
        let westZone = WorkoutTrendsAggregator.bucketingTimeZone(
            recordedUTCOffsetSeconds: west!.utcOffsetSeconds,
            fallback: fallback
        )
        XCTAssertEqual(eastZone.secondsFromGMT(), 28_800)
        XCTAssertEqual(westZone.secondsFromGMT(), -18_000)
        XCTAssertNotEqual(eastZone.secondsFromGMT(), westZone.secondsFromGMT())
    }

    // MARK: - Civil-calendar edge cases

    func testCivilDateFieldsAreExtracted() {
        guard let parsed = AppleHealthDateParser.parse("2026-09-24 23:59:58 +0800") else {
            return XCTFail("failed to parse")
        }
        XCTAssertEqual(parsed.year, 2026)
        XCTAssertEqual(parsed.month, 9)
        XCTAssertEqual(parsed.day, 24)
        XCTAssertEqual(parsed.hour, 23)
        XCTAssertEqual(parsed.minute, 59)
        XCTAssertEqual(parsed.second, 58)
    }

    func testCenturyLeapRuleIsApplied() {
        // 1900 is not a leap year; 2000 is.
        XCTAssertTrue(AppleHealthDateParser.isLeapYear(2000))
        XCTAssertFalse(AppleHealthDateParser.isLeapYear(1900))
        XCTAssertFalse(AppleHealthDateParser.isLeapYear(2026))
        XCTAssertTrue(AppleHealthDateParser.isLeapYear(2024))
    }

    func testDaysFromCivilMatchesCalendarAtItsBoundaries() {
        // One row per boundary of the era arithmetic. The expected day counts
        // come from an independent oracle (Python's `datetime.date`).
        let rows: [(label: String, year: Int, month: Int, day: Int, days: Int64)] = [
            ("last day before the epoch", 1969, 12, 31, -1),
            ("the epoch", 1970, 1, 1, 0),
            ("leap day: last day of a 400-year era", 2000, 2, 29, 11_016),
            ("first day of the next era", 2000, 3, 1, 11_017),
            ("January: the month belongs to the year before", 2024, 1, 15, 19_737),
        ]
        for row in rows {
            XCTAssertEqual(
                AppleHealthDateParser.daysFromCivil(year: row.year, month: row.month, day: row.day),
                row.days,
                row.label
            )
        }
    }

    // MARK: - Buffer overload

    func testBufferOverloadAgreesWithStringOverload() {
        let text = "2026-09-01 08:00:00 +0530"
        var utf8 = Array(text.utf8)
        let fromBuffer = AppleHealthDateParser.parse(&utf8)
        let fromString = AppleHealthDateParser.parse(text)
        XCTAssertEqual(fromBuffer, fromString)
        XCTAssertNotNil(fromBuffer)
    }
}

@Suite struct AppleHealthDateParserCaseTests {
    /// An independent check of the same format, using `DateFormatter`.
    ///
    /// `en_US_POSIX` is mandatory here: with a user locale such as `ar_SA` a
    /// Gregorian pattern can emit non-ASCII digits and the round trip breaks.
    /// The offset pattern is `Z`, which renders `+0800` — **not** `ZZZZ`, which
    /// expects a localized zone name like "GMT+08:00".
    private static func oracle() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter
    }

    struct ParseRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let text: String
        let expectedInstant: TimeInterval
        let expectedOffset: Int
    }

    // Expected instants below were computed with an independent oracle
    // (Python's `datetime.strptime` with `%z`), not by hand — a hand-computed
    // literal that happens to match a hand-rolled parser proves nothing.
    @Test(arguments: [
        // Offsets with a minutes part, one per sign. 2026-09-01 08:00:00 +0530
        // is 2026-09-01 02:30:00 UTC. Half-hour zones are where an hours-only
        // offset parser goes wrong.
        ParseRow(
            testDescription: "testNonHourOffsetParsesCorrectly",
            text: "2026-09-01 08:00:00 +0530", expectedInstant: 1_788_229_800, expectedOffset: 19_800
        ),
        // 2026-09-01 08:00:00 -0930 is 2026-09-01 17:30:00 UTC.
        ParseRow(
            testDescription: "testNegativeNonHourOffsetParsesCorrectly",
            text: "2026-09-01 08:00:00 -0930", expectedInstant: 1_788_283_800, expectedOffset: -34_200
        ),
        ParseRow(
            testDescription: "testLeapDayParses",
            text: "2024-02-29 12:00:00 +0000", expectedInstant: 1_709_208_000, expectedOffset: 0
        ),
        ParseRow(
            testDescription: "testEpochBoundaryParses",
            text: "1970-01-01 00:00:00 +0000", expectedInstant: 0, expectedOffset: 0
        ),
        // 1969-12-31 23:59:59 UTC is -1 second.
        ParseRow(
            testDescription: "testPreEpochDateParses",
            text: "1969-12-31 23:59:59 +0000", expectedInstant: -1, expectedOffset: 0
        ),
    ])
    func edgeDatesParse(_ row: ParseRow) throws {
        let parsed = try #require(AppleHealthDateParser.parse(row.text), "failed to parse \(row.text)")
        #expect(parsed.date.timeIntervalSince1970 == row.expectedInstant, "instant for \(row.text)")
        #expect(parsed.utcOffsetSeconds == row.expectedOffset, "offset for \(row.text)")
        // Cross-check against the independent implementation.
        let oracleDate = try #require(Self.oracle().date(from: row.text), "oracle rejected \(row.text)")
        #expect(
            parsed.date.timeIntervalSince1970 == oracleDate.timeIntervalSince1970,
            "disagrees with DateFormatter for \(row.text)"
        )
    }

    struct RejectRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let inputs: [(text: String, why: String)]
    }

    @Test(arguments: [
        // 25 characters with one fault: `T`, not a space, between date and time.
        RejectRow(testDescription: "testRejectsTSeparator", inputs: [("2026-09-01T08:00:00 +0800", "T separator")]),
        // The forms the parser's contract names as refused (`Z`, `±hh:mm`,
        // fractional seconds) are all refused here, by length alone.
        RejectRow(testDescription: "testRejectsWrongLength", inputs: [
            ("2026-09-01 08:00:00", "shorter: no offset"),
            ("", "empty"),
            ("2026-09-01 08:00:00 +08:00", "one longer: colon in the offset"),
        ]),
        RejectRow(testDescription: "testRejectsOutOfRangeComponents", inputs: [
            "2026-13-01 08:00:00 +0800",
            "2026-00-01 08:00:00 +0800",
            "2026-09-00 08:00:00 +0800",
            "2026-09-32 08:00:00 +0800",
            "2026-09-01 24:00:00 +0800",
            "2026-09-01 08:60:00 +0800",
            "2026-09-01 08:00:60 +0800",
        ].map { ($0, $0) }),
        RejectRow(testDescription: "testRejectsOutOfRangeOffset", inputs: [
            ("2026-09-01 08:00:00 +2500", "out-of-range offset"),
        ]),
        RejectRow(testDescription: "testNonLeapYearFebruary29IsRejected", inputs: [
            ("2026-02-29 12:00:00 +0000", "February 29 in a non-leap year"),
        ]),
        RejectRow(testDescription: "testRejectsNonDigits", inputs: [
            ("2026-09-O1 08:00:00 +0800", "a letter in a numeric field"),
            ("2026-09-01 08:00:00 *0800", "a sign that is not + or -"),
        ]),
        RejectRow(testDescription: "testRejectsMisplacedSeparators", inputs: [
            ("2026/09/01 08:00:00 +0800", "date separators"),
            ("2026-09-01 08-00-00 +0800", "time separators"),
        ]),
    ])
    func rejectsMalformedInput(_ row: RejectRow) {
        for input in row.inputs {
            #expect(AppleHealthDateParser.parse(input.text) == nil, "\(input.why)")
        }
    }
}
