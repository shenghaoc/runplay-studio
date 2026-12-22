import Foundation
import GameplayKit
import Testing
@testable import RunPlayCore

/// The parser must give the dates that Foundation gives, or none.
@Suite struct UTCTimestampParserTests {
    private let style = Date.ISO8601FormatStyle()

    /// Every 5 days and some seconds from 1600 to 2400: month ends, leap days
    /// and century years.
    @Test func testDatesMatchFoundation() throws {
        let dates = stride(from: -11_676_096_000.0, to: 13_569_465_600, by: 432_000 + 3_661).map(Date.init(timeIntervalSince1970:))
        let strings = dates.map(style.format)

        #expect(strings.map(UTCTimestampParser.date) == dates)
        #expect(try strings.map(style.parse) == dates)
    }

    /// The seed is fixed, so a failure can be repeated.
    @Test func testRandomDatesMatchFoundation() throws {
        let generator = GKMersenneTwisterRandomSource(seed: 360)
        let recent = (0..<2_500).map { _ in generator.nextInt(upperBound: 4_102_444_800) }
        let fullRange = (0..<2_500).map { _ in -11_676_096_000 + generator.nextInt(upperBound: 265_078_396_800) }
        let dates = (recent + fullRange).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let strings = dates.map(style.format)

        #expect(strings.map(UTCTimestampParser.date) == dates)
        #expect(try strings.map(style.parse) == dates)
    }

    /// Foundation decides on these, so the parser must not give a date.
    @Test(arguments: [
        "1582-10-15T00:00:00Z", "1599-12-31T23:59:59Z", "0001-01-01T00:00:00Z",
        "2026-12-17T05:30:00.5Z", "2026-12-17T05:30:00,5Z", "2026-12-17T05:30:00+08:00", "2026-12-17T05:30:00-0530",
        "2026-12-17T05:30:00z", "2026-12-17T05:30:00", "", "not a date at all!!!", "2026-12-17", "2026-12-17 05:30:00Z",
        "2026/12/17T05:30:00Z", "2026-12-1xT05:30:00Z", "+026-12-17T05:30:00Z", "2026-12-17T05:30:00ZZ",
        " 2026-12-17T05:30:00Z", "２026-12-17T05:30Z",
        "2026-00-10T00:00:00Z", "2026-13-01T00:00:00Z", "2026-12-00T00:00:00Z", "2026-12-32T00:00:00Z",
        "2026-02-29T00:00:00Z", "2024-02-30T00:00:00Z", "1900-02-29T00:00:00Z", "2026-04-31T00:00:00Z",
        "2026-12-17T24:00:00Z", "2026-12-17T05:60:00Z", "2026-12-17T05:30:60Z", "2016-12-31T23:59:60Z",
    ])
    func testOtherFormsAreLeftToFoundation(_ string: String) {
        #expect(UTCTimestampParser.date(from: string) == nil)
    }
}
