import GameplayKit
import Foundation
import Testing
@testable import RunPlayCore

/// The common form's own parser must give the format style's date.
@Suite struct XMLWorkoutTimestampParserTests {
    private func assertMatchesFormatStyle(_ strings: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        for string in strings {
            #expect(
                XMLWorkoutTimestampParser.date(from: string) == XMLWorkoutTimestampParser.formatStyleDate(from: string),
                Comment(rawValue: string),
                sourceLocation: sourceLocation
            )
        }
    }

    @Test func testEdgesOfTheCommonFormMatchTheFormatStyle() {
        assertMatchesFormatStyle([
            "1970-01-01T00:00:00Z", "1969-12-31T23:59:59Z", "2024-02-29T12:00:00Z", "2000-02-29T00:00:00Z",
            "2026-12-31T23:59:59Z", "9999-12-31T23:59:59Z", "1600-01-01T00:00:00Z", "1582-10-04T00:00:00Z",
            "1582-10-15T00:00:00Z", "0001-01-01T00:00:00Z",
        ])
    }

    @Test func testOtherFormsMatchTheFormatStyle() {
        assertMatchesFormatStyle([
            "2026-12-17T05:30:00.5Z", "2026-12-17T05:30:00.123Z", "2026-12-17T05:30:00.123456Z", "2026-12-17T05:30:00,5Z",
            "2026-12-17T05:30:00+08:00", "2026-12-17T05:30:00-0530", "2026-12-17T05:30:00+00:00", "2026-12-17T05:30:00+08",
            "2026-12-17T05:30:00.25+08:00", "2026-12-17T05:30:00z", "2026-12-17T05:30:00",
            "", "not a date at all!!!", "2026-12-17", "2026-12-17 05:30:00Z", "2026/12/17T05:30:00Z", "2026-12-1xT05:30:00Z",
            "+026-12-17T05:30:00Z", "2026-12-17T05:30:00ZZ", " 2026-12-17T05:30:00Z", "２026-12-17T05:30Z",
        ])
    }

    /// The format style may reject an impossible value or roll it over.
    /// Either way the result must be the same.
    @Test func testImpossibleValuesMatchTheFormatStyle() {
        assertMatchesFormatStyle([
            "2026-00-10T00:00:00Z", "2026-13-01T00:00:00Z", "2026-12-00T00:00:00Z", "2026-12-32T00:00:00Z",
            "2026-02-29T00:00:00Z", "2026-02-30T00:00:00Z", "2024-02-30T00:00:00Z", "1900-02-29T00:00:00Z", "2026-04-31T00:00:00Z",
            "2026-12-17T24:00:00Z", "2026-12-17T24:00:01Z", "2026-12-17T25:00:00Z", "2026-12-17T99:00:00Z",
            "2026-12-17T05:60:00Z", "2026-12-17T05:99:00Z", "2026-12-17T05:30:60Z", "2026-12-17T05:30:61Z", "2026-12-17T05:30:99Z",
            "2016-12-31T23:59:60Z", "2026-02-30T24:60:60Z",
        ])
    }

    /// Random times from 1600 to 9999 in the common form. Each must be read
    /// without the format style, and give its date. The seed is fixed, so a
    /// failure can be repeated.
    @Test func testRandomTimesInTheCommonFormMatchTheFormatStyle() {
        let generator = GKMersenneTwisterRandomSource(seed: 3_401)
        let recent = (0..<2_500).map { _ in generator.nextInt(upperBound: 4_102_444_800) }
        let fullRange = (0..<2_500).map { _ in -11_676_096_000 + generator.nextInt(upperBound: 265_078_396_800) }
        for seconds in recent + fullRange {
            let date = Date(timeIntervalSince1970: TimeInterval(seconds))
            let string = date.formatted(.iso8601)
            #expect(LibraryDateParser.parseEncoderForm(string) == date, Comment(rawValue: string))
            #expect(XMLWorkoutTimestampParser.formatStyleDate(from: string) == date, Comment(rawValue: string))
        }
    }
}

/// Timestamps as GPS watches, apps and services write them must read as the
/// instant they name, to the microsecond.
@Suite struct XMLWorkoutTimestampRealWorldFormTests {
    private static let zones = ["Z", "+00:00", "+08:00", "-05:00", "+05:30", "-03:30", "+0800", ""]

    /// `2026-12-17T05:30:00` plus `digits` fractional digits and `zone`, at
    /// `seconds` past 1970 as wall time in that zone.
    private static func timestamp(_ seconds: Int, fraction: Int, digits: Int, zone: String) -> String {
        // The standard form in UTC, without its `Z`.
        var text = String(Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(.iso8601).dropLast())
        if digits > 0 {
            text += "." + String(fractionDigits(fraction).prefix(digits))
        }
        return text + zone
    }

    /// `fraction` nanoseconds as nine digits.
    private static func fractionDigits(_ fraction: Int) -> String {
        let value = String(fraction)
        return String(repeating: "0", count: max(0, 9 - value.count)) + value
    }

    /// The instant that `timestamp` names, or nil without a zone.
    private static func instant(_ seconds: Int, fraction: Int, digits: Int, zone: String) -> TimeInterval? {
        guard !zone.isEmpty else { return nil }
        let written = digits > 0 ? Double("0." + fractionDigits(fraction).prefix(digits))! : 0
        return TimeInterval(seconds - offsetSeconds(zone)) + written
    }

    /// The offset that `zone` adds to UTC, in seconds.
    private static func offsetSeconds(_ zone: String) -> Int {
        guard let sign = zone.first, sign == "+" || sign == "-" else { return 0 }
        let digits = zone.dropFirst().filter(\.isNumber)
        let hours = Int(digits.prefix(2)) ?? 0
        let minutes = Int(digits.dropFirst(2)) ?? 0
        return (sign == "-" ? -1 : 1) * (hours * 3_600 + minutes * 60)
    }

    private func assertInstant(
        _ date: Date?, _ expected: TimeInterval?, _ text: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard let expected else {
            return #expect(date == nil, Comment(rawValue: text), sourceLocation: sourceLocation)
        }
        guard let date else { Issue.record("\(text) did not read", sourceLocation: sourceLocation); return }
        #expect(abs(date.timeIntervalSince1970 - expected) <= 1e-6, Comment(rawValue: text), sourceLocation: sourceLocation)
    }

    /// No fraction and one to nine fractional digits; `Z`, numeric offsets
    /// and no time zone, which reads as nil.
    @Test func testWatchAndServiceFormsRead() {
        let generator = GKMersenneTwisterRandomSource(seed: 370)
        for _ in 0..<200 {
            let seconds = 946_684_800 + generator.nextInt(upperBound: 3_155_760_000)
            let fraction = generator.nextInt(upperBound: 1_000_000_000)
            for zone in Self.zones {
                for digits in 0...9 {
                    let text = Self.timestamp(seconds, fraction: fraction, digits: digits, zone: zone)
                    assertInstant(
                        XMLWorkoutTimestampParser.date(from: text),
                        Self.instant(seconds, fraction: fraction, digits: digits, zone: zone),
                        text
                    )
                }
            }
        }
    }

    /// Points timed in every form, through the GPX and TCX importers.
    @Test(arguments: ["GPX", "TCX"])
    func testImportedPointTimesAreTheWrittenInstants(label: String) throws {
        let start = 1_766_000_000
        // Each point is 2 s after the one before, written as wall time in
        // its own zone.
        let forms = (0..<70).map { index in
            let zone = Self.zones[index % (Self.zones.count - 1)]
            let seconds = start + index * 2 + Self.offsetSeconds(zone)
            let fraction = index * 13_579_246 % 1_000_000_000
            return (
                text: Self.timestamp(seconds, fraction: fraction, digits: index % 10, zone: zone),
                instant: Self.instant(seconds, fraction: fraction, digits: index % 10, zone: zone)!
            )
        }
        let times = forms.map(\.text)
        let expected = forms.map(\.instant)
        #expect(expected == expected.sorted(), "the fixture's times must rise")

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

        let workout: RunWorkout
        if label == "GPX" {
            workout = try GPXImporter().importWorkout(from: WorkoutImportInput(
                data: Data(gpx.utf8), fileExtension: "gpx", suggestedName: "forms"
            ))
        } else {
            workout = try TCXImporter().importWorkout(from: WorkoutImportInput(
                data: Data(tcx.utf8), fileExtension: "tcx", suggestedName: "forms"
            ))
        }
        #expect(workout.routePoints.count == expected.count, Comment(rawValue: label))
        for (point, form) in zip(workout.routePoints, forms) {
            assertInstant(point.timestamp, form.instant, "\(label) \(form.text)")
        }
        assertInstant(workout.metadata.startDate, expected[0], "\(label) start")
    }
}
