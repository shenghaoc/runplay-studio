import XCTest
@testable import RunPlayCore

/// The library's date strategy must behave as `JSONDecoder`'s `.iso8601`.
final class LibraryDateParserTests: XCTestCase {
    private func decode(_ string: String, _ strategy: JSONDecoder.DateDecodingStrategy) throws -> Date {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = strategy
        return try decoder.decode([Date].self, from: JSONEncoder().encode([string]))[0]
    }

    private func assertMatchesFoundation(_ strings: [String], file: StaticString = #filePath, line: UInt = #line) {
        for string in strings {
            let expected = Result { try decode(string, .iso8601) }
            let actual = Result { try decode(string, LibraryDateParser.decodingStrategy) }
            switch (expected, actual) {
            case (.success(let expected), .success(let actual)):
                XCTAssertEqual(actual, expected, string, file: file, line: line)
            case (.failure(DecodingError.dataCorrupted), .failure(DecodingError.dataCorrupted)):
                break
            default:
                XCTFail("\(string): expected \(expected), got \(actual)", file: file, line: line)
            }
        }
    }

    /// Every 5 days and some seconds from 1600 to 2400, as the encoder writes
    /// them: month ends, leap days and century years.
    func testEncodedDatesMatchFoundation() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let dates = stride(from: -11_676_096_000.0, to: 13_569_465_600, by: 432_000 + 3_661).map(Date.init(timeIntervalSince1970:))
        let data = try encoder.encode(dates)
        let strings = try JSONDecoder().decode([String].self, from: data)

        XCTAssertEqual(strings.map(LibraryDateParser.parseEncoderForm), dates)
        let foundation = JSONDecoder()
        foundation.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try foundation.decode([Date].self, from: data), dates)
    }

    func testEdgesOfTheEncoderFormMatchFoundation() {
        assertMatchesFoundation([
            "1970-01-01T00:00:00Z", "1969-12-31T23:59:59Z", "2024-02-29T12:00:00Z", "2000-02-29T00:00:00Z",
            "2026-12-31T23:59:59Z", "9999-12-31T23:59:59Z", "1600-01-01T00:00:00Z", "1582-10-04T00:00:00Z",
            "1582-10-15T00:00:00Z", "0001-01-01T00:00:00Z",
        ])
    }

    func testFractionalSecondsMatchFoundation() {
        assertMatchesFoundation([
            "2026-12-17T05:30:00.5Z", "2026-12-17T05:30:00.123Z", "2026-12-17T05:30:00.123456Z", "2026-12-17T05:30:00,5Z",
        ])
    }

    func testTimeZoneOffsetsMatchFoundation() {
        assertMatchesFoundation([
            "2026-12-17T05:30:00+08:00", "2026-12-17T05:30:00-0530", "2026-12-17T05:30:00+00:00", "2026-12-17T05:30:00+08",
            "2026-12-17T05:30:00.25+08:00", "2026-12-17T05:30:00z", "2026-12-17T05:30:00",
        ])
    }

    func testInvalidInputMatchesFoundation() {
        assertMatchesFoundation([
            "", "not a date at all!!!", "2026-12-17", "2026-12-17 05:30:00Z", "2026/12/17T05:30:00Z", "2026-12-1xT05:30:00Z",
            "+026-12-17T05:30:00Z", "2026-12-17T05:30:00ZZ", " 2026-12-17T05:30:00Z", "２026-12-17T05:30Z",
        ])
    }

    /// Foundation may reject an impossible value or roll it over. Either way
    /// the result must be the same.
    func testImpossibleValuesMatchFoundation() {
        assertMatchesFoundation([
            "2026-00-10T00:00:00Z", "2026-13-01T00:00:00Z", "2026-12-00T00:00:00Z", "2026-12-32T00:00:00Z",
            "2026-02-29T00:00:00Z", "2026-02-30T00:00:00Z", "2024-02-30T00:00:00Z", "1900-02-29T00:00:00Z", "2026-04-31T00:00:00Z",
            "2026-12-17T24:00:00Z", "2026-12-17T24:00:01Z", "2026-12-17T25:00:00Z", "2026-12-17T99:00:00Z",
            "2026-12-17T05:60:00Z", "2026-12-17T05:99:00Z", "2026-12-17T05:30:60Z", "2026-12-17T05:30:61Z", "2026-12-17T05:30:99Z",
            "2016-12-31T23:59:60Z", "2026-02-30T24:60:60Z",
            "2026-12-17T05:30:00+14:00", "2026-12-17T05:30:00+15:00", "2026-12-17T05:30:00+24:00", "2026-12-17T05:30:00-24:00",
            "2026-12-17T05:30:00+99:99", "2026-12-17T05:30:00-99:00", "2026-12-17T05:30:00+08:60", "2026-12-17T05:30:00+0899",
            "2026-02-30T05:30:00+08:00",
        ])
    }

    /// The seed is fixed, so a failure can be repeated.
    func testRandomDatesRoundTripAsInFoundation() throws {
        var generator = SplitMix64(state: 360)
        let recent = (0..<2_500).map { _ in Int.random(in: 0..<4_102_444_800, using: &generator) }
        let fullRange = (0..<2_500).map { _ in Int.random(in: -11_676_096_000..<253_402_300_800, using: &generator) }
        let dates = (recent + fullRange).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(dates)
        let foundation = JSONDecoder()
        foundation.dateDecodingStrategy = .iso8601
        let library = JSONDecoder()
        library.dateDecodingStrategy = LibraryDateParser.decodingStrategy

        let strings = try JSONDecoder().decode([String].self, from: data)
        XCTAssertEqual(strings.map(LibraryDateParser.parseEncoderForm), dates, "a date fell back to Foundation or changed")
        XCTAssertEqual(try library.decode([Date].self, from: data), dates)
        XCTAssertEqual(try foundation.decode([Date].self, from: data), dates)
    }

    func testValueThatIsNotAStringFailsAsFoundationDoes() {
        for strategy in [JSONDecoder.DateDecodingStrategy.iso8601, LibraryDateParser.decodingStrategy] {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = strategy
            XCTAssertThrowsError(try decoder.decode([Date].self, from: Data("[12]".utf8))) { error in
                guard case DecodingError.typeMismatch = error else { return XCTFail("\(error)") }
            }
        }
    }
}

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
