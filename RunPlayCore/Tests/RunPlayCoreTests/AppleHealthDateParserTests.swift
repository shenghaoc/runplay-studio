import Foundation
import Testing
import XCTest
@testable import RunPlayCore

/// Covers ``AppleHealthDateParser``: the `yyyy-MM-dd HH:mm:ss ±hhmm` format
/// Apple Health writes. Several tests cross-check against `DateFormatter` with
/// `en_US_POSIX`, an implementation independent of the parser's format style.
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
        RejectRow(testDescription: "testRejectsAMissingOrColonOffset", inputs: [
            ("2026-09-01 08:00:00", "no offset"),
            ("", "empty"),
            ("2026-09-01 08:00:00 +08:00", "colon in the offset"),
        ]),
        RejectRow(testDescription: "testRejectsOutOfRangeOffset", inputs: [
            ("2026-09-01 08:00:00 +2500", "out-of-range offset"),
        ]),
        RejectRow(testDescription: "testRejectsNonDigits", inputs: [
            ("2026-09-O1 08:00:00 +0800", "a letter in a numeric field"),
            ("2026-09-01 08:00:00 *0800", "a sign that is not + or -"),
        ]),
        RejectRow(testDescription: "testRejectsMisplacedSeparators", inputs: [
            ("2026/09/01 08:00:00 +0800", "date separators"),
            ("2026-09-01 08-00-00 +0800", "time separators"),
        ]),
        // `Date.ISO8601FormatStyle` rolls each of these over to a real date.
        RejectRow(testDescription: "testRejectsImpossibleDatesAndTimes", inputs: [
            ("2026-02-29 08:00:00 +0800", "29 February of a common year"),
            ("2026-04-31 08:00:00 +0800", "31 April"),
            ("2026-09-01 24:00:00 +0800", "hour 24"),
            ("2026-09-01 08:00:60 +0800", "second 60"),
        ]),
        // `Date.ISO8601FormatStyle` reads a prefix and ignores the rest.
        RejectRow(testDescription: "testRejectsTextAfterTheTimestamp", inputs: [
            ("2026-09-01 08:00:00 +0000 +0800", "a second offset"),
            ("2026-09-01 08:00:00 +00001", "a sixth offset character"),
            ("2026-09-01 08:00:0 +08001", "25 characters, short seconds"),
            ("2026-09-01 08:00:00x+0800", "no space before the offset"),
        ]),
    ])
    func rejectsMalformedInput(_ row: RejectRow) {
        for input in row.inputs {
            #expect(AppleHealthDateParser.parse(input.text) == nil, "\(input.why)")
        }
    }
}
