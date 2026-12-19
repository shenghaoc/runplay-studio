import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// GPX and TCX timestamps must read as `ISO8601DateFormatter` reads them.
final class XMLWorkoutTimestampParserTests: XCTestCase {
    private func assertMatchesFormatter(_ strings: [String], file: StaticString = #filePath, line: UInt = #line) {
        for string in strings {
            XCTAssertEqual(
                XMLWorkoutTimestampParser.date(from: string),
                XMLWorkoutTimestampParser.formatterDate(from: string),
                string,
                file: file,
                line: line
            )
        }
    }

    func testEdgesOfTheCommonFormMatchTheFormatter() {
        assertMatchesFormatter([
            "1970-01-01T00:00:00Z", "1969-12-31T23:59:59Z", "2024-02-29T12:00:00Z", "2000-02-29T00:00:00Z",
            "2026-12-31T23:59:59Z", "9999-12-31T23:59:59Z", "1600-01-01T00:00:00Z", "1582-10-04T00:00:00Z",
            "1582-10-15T00:00:00Z", "0001-01-01T00:00:00Z",
        ])
    }

    func testOtherFormsMatchTheFormatter() {
        assertMatchesFormatter([
            "2026-12-17T05:30:00.5Z", "2026-12-17T05:30:00.123Z", "2026-12-17T05:30:00.123456Z", "2026-12-17T05:30:00,5Z",
            "2026-12-17T05:30:00+08:00", "2026-12-17T05:30:00-0530", "2026-12-17T05:30:00+00:00", "2026-12-17T05:30:00+08",
            "2026-12-17T05:30:00.25+08:00", "2026-12-17T05:30:00z", "2026-12-17T05:30:00",
            "", "not a date at all!!!", "2026-12-17", "2026-12-17 05:30:00Z", "2026/12/17T05:30:00Z", "2026-12-1xT05:30:00Z",
            "+026-12-17T05:30:00Z", "2026-12-17T05:30:00ZZ", " 2026-12-17T05:30:00Z", "２026-12-17T05:30Z",
        ])
    }

    /// The formatter may reject an impossible value or roll it over. Either
    /// way the result must be the same.
    func testImpossibleValuesMatchTheFormatter() {
        assertMatchesFormatter([
            "2026-00-10T00:00:00Z", "2026-13-01T00:00:00Z", "2026-12-00T00:00:00Z", "2026-12-32T00:00:00Z",
            "2026-02-29T00:00:00Z", "2026-02-30T00:00:00Z", "2024-02-30T00:00:00Z", "1900-02-29T00:00:00Z", "2026-04-31T00:00:00Z",
            "2026-12-17T24:00:00Z", "2026-12-17T24:00:01Z", "2026-12-17T25:00:00Z", "2026-12-17T99:00:00Z",
            "2026-12-17T05:60:00Z", "2026-12-17T05:99:00Z", "2026-12-17T05:30:60Z", "2026-12-17T05:30:61Z", "2026-12-17T05:30:99Z",
            "2016-12-31T23:59:60Z", "2026-02-30T24:60:60Z",
        ])
    }

    /// Random times from 1600 to 9999 in the common form. Each must be read
    /// without the formatter, and give the formatter's date. The seed is
    /// fixed, so a failure can be repeated.
    func testRandomTimesInTheCommonFormMatchTheFormatter() {
        var generator = SplitMix64(state: 3_401)
        let recent = (0..<2_500).map { _ in Int.random(in: 0..<4_102_444_800, using: &generator) }
        let fullRange = (0..<2_500).map { _ in Int.random(in: -11_676_096_000..<253_402_300_800, using: &generator) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        for seconds in recent + fullRange {
            let date = Date(timeIntervalSince1970: TimeInterval(seconds))
            let string = formatter.string(from: date)
            XCTAssertEqual(LibraryDateParser.parseEncoderForm(string), date, string)
            XCTAssertEqual(XMLWorkoutTimestampParser.formatterDate(from: string), date, string)
        }
    }
}

/// Timestamps as GPS watches, apps and services write them must read as the
/// import read them before the common form had its own parser.
final class XMLWorkoutTimestampRealWorldFormTests: XCTestCase {
    /// The rule GPX and TCX import used before: an independent copy, so the
    /// comparison does not rest on the code under test.
    // The tests in this class run one at a time, so the formatters are not shared.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let standard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func dateAsBefore(_ string: String) -> Date? {
        if string.contains(".") {
            return fractional.date(from: string) ?? standard.date(from: string)
        }
        return standard.date(from: string)
    }

    private static let zones = ["Z", "+00:00", "+08:00", "-05:00", "+05:30", "-03:30", "+0800", ""]

    /// `2026-12-17T05:30:00` plus `digits` fractional digits and `zone`, at
    /// `seconds` past 1970 as wall time in that zone.
    private static func timestamp(_ seconds: Int, fraction: Int, digits: Int, zone: String) -> String {
        // The standard form in UTC, without its `Z`.
        var text = String(standard.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))).dropLast())
        if digits > 0 {
            let value = String(fraction)
            text += "." + String(repeating: "0", count: max(0, 9 - value.count)) + value
            text = String(text.dropLast(9 - digits))
        }
        return text + zone
    }

    /// The offset that `zone` adds to UTC, in seconds.
    private static func offsetSeconds(_ zone: String) -> Int {
        guard let sign = zone.first, sign == "+" || sign == "-" else { return 0 }
        let digits = zone.dropFirst().filter(\.isNumber)
        let hours = Int(digits.prefix(2)) ?? 0
        let minutes = Int(digits.dropFirst(2)) ?? 0
        return (sign == "-" ? -1 : 1) * (hours * 3_600 + minutes * 60)
    }

    private func corpus() -> [String] {
        var generator = SplitMix64(state: 370)
        var strings: [String] = []
        for _ in 0..<200 {
            let seconds = Int.random(in: 946_684_800..<4_102_444_800, using: &generator)
            let fraction = Int.random(in: 0..<1_000_000_000, using: &generator)
            for zone in Self.zones {
                for digits in 0...9 {
                    strings.append(Self.timestamp(seconds, fraction: fraction, digits: digits, zone: zone))
                }
            }
        }
        return strings
    }

    /// No fraction and one to nine fractional digits; `Z`, numeric offsets
    /// and no time zone.
    func testWatchAndServiceFormsReadAsBefore() {
        var read = 0
        for string in corpus() {
            let before = Self.dateAsBefore(string)
            XCTAssertEqual(XMLWorkoutTimestampParser.date(from: string), before, string)
            if before != nil { read += 1 }
        }
        // Every form with a zone reads; text without one reads as nil, as before.
        XCTAssertEqual(read, 200 * (Self.zones.count - 1) * 10)
    }

    /// Points timed in every form, through the GPX and TCX importers.
    func testImportedPointTimesAreThoseReadBefore() throws {
        let start = 1_766_000_000
        // Each point is 2 s after the one before, written as wall time in
        // its own zone.
        let times = (0..<70).map { index in
            let zone = Self.zones[index % (Self.zones.count - 1)]
            return Self.timestamp(
                start + index * 2 + Self.offsetSeconds(zone),
                fraction: index * 13_579_246 % 1_000_000_000,
                digits: index % 10,
                zone: zone
            )
        }
        let expected = try times.map { try XCTUnwrap(Self.dateAsBefore($0), $0) }
        XCTAssertEqual(expected, expected.sorted(), "the fixture's times must rise")

        var gpx = "<?xml version=\"1.0\"?><gpx version=\"1.1\" creator=\"test\"><trk><trkseg>"
        var tcx = "<?xml version=\"1.0\"?><TrainingCenterDatabase><Activities><Activity Sport=\"Running\">"
        tcx += "<Id>\(times[0])</Id><Lap StartTime=\"\(times[0])\"><Track>"
        for (index, time) in times.enumerated() {
            let latitude = 1.3 + Double(index) * 0.00002
            gpx += "<trkpt lat=\"\(latitude)\" lon=\"103.8\"><ele>10</ele><time>\(time)</time></trkpt>"
            tcx += "<Trackpoint><Time>\(time)</Time><Position><LatitudeDegrees>\(latitude)</LatitudeDegrees>"
            tcx += "<LongitudeDegrees>103.8</LongitudeDegrees></Position><AltitudeMeters>10</AltitudeMeters></Trackpoint>"
        }
        gpx += "</trkseg></trk></gpx>"
        tcx += "</Track></Lap></Activity></Activities></TrainingCenterDatabase>"

        let fromGPX = try GPXImporter().importWorkout(from: WorkoutImportInput(
            data: Data(gpx.utf8), fileExtension: "gpx", suggestedName: "forms"
        ))
        let fromTCX = try TCXImporter().importWorkout(from: WorkoutImportInput(
            data: Data(tcx.utf8), fileExtension: "tcx", suggestedName: "forms"
        ))
        XCTAssertEqual(fromGPX.routePoints.map(\.timestamp), expected)
        XCTAssertEqual(fromTCX.routePoints.map(\.timestamp), expected)
        XCTAssertEqual(fromGPX.metadata.startDate, expected[0])
        XCTAssertEqual(fromTCX.metadata.startDate, expected[0])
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
