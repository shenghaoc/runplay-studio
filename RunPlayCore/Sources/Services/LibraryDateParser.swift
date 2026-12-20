import Foundation

/// Parses the library's dates without Foundation's shared calendar.
///
/// `JSONDecoder`'s `.iso8601` strategy uses one calendar and time zone for
/// every date in the process. Workout files decoded at the same time spend most
/// of their time on the reference counts of those two objects, because every
/// route point has a date. A separate `Date.ISO8601FormatStyle` for each file
/// still contends: eight threads each parsing 200,000 strings with their own
/// style took about ten times as long as one thread parsing all 1.6 million
/// (Xcode 27.3, Apple silicon). An `ISO8601DateFormatter` is far slower.
///
/// Only the form that `JSONEncoder`'s `.iso8601` strategy writes,
/// `2026-12-17T05:30:00Z`, is read here. Every other string goes to Foundation,
/// so the accepted strings and their dates are those of `.iso8601`. GPX and
/// TCX import read the same form with it; see `XMLWorkoutTimestampParser`.
package enum LibraryDateParser {
    static let decodingStrategy = JSONDecoder.DateDecodingStrategy.custom { decoder in
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        if let date = parseEncoderForm(string) { return date }
        guard let date = try? Date(string, strategy: .iso8601) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected date string to be ISO8601-formatted."
            )
        }
        return date
    }

    /// The date of `yyyy-MM-ddTHH:mm:ssZ`, or nil for any other string. Years
    /// before 1600 are left to Foundation, whose calendar changes in 1582.
    package static func parseEncoderForm(_ string: String) -> Date? {
        var string = string
        string.makeContiguousUTF8()
        let text = string.utf8.span
        guard text.count == 20, hasEncoderSeparators(text),
              let year = number(in: text, 0..<4), year >= 1_600,
              let month = number(in: text, 5..<7), (1...12).contains(month),
              let day = number(in: text, 8..<10), (1...dayCount(year: year, month: month)).contains(day),
              let time = secondsIntoDay(text)
        else { return nil }
        let seconds = daysSince1970(year: year, month: month, day: day) * 86_400 + time
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func hasEncoderSeparators(_ text: Span<UInt8>) -> Bool {
        text[4] == UInt8(ascii: "-") && text[7] == UInt8(ascii: "-") && text[10] == UInt8(ascii: "T")
            && text[13] == UInt8(ascii: ":") && text[16] == UInt8(ascii: ":") && text[19] == UInt8(ascii: "Z")
    }

    private static func number(in text: Span<UInt8>, _ range: Range<Int>) -> Int? {
        var value = 0
        for index in range {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(text[index]) else { return nil }
            value = value * 10 + Int(text[index] - UInt8(ascii: "0"))
        }
        return value
    }

    private static func secondsIntoDay(_ text: Span<UInt8>) -> Int? {
        guard let hour = number(in: text, 11..<13), hour < 24,
              let minute = number(in: text, 14..<16), minute < 60,
              let second = number(in: text, 17..<19), second < 60
        else { return nil }
        return hour * 3_600 + minute * 60 + second
    }

    private static func dayCount(year: Int, month: Int) -> Int {
        switch month {
        case 2: year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Days in the Gregorian calendar, with the year counted from March so the
    /// leap day comes last.
    private static func daysSince1970(year: Int, month: Int, day: Int) -> Int {
        let marchYear = month > 2 ? year : year - 1
        let marchMonth = month > 2 ? month - 3 : month + 9
        let leapDays = marchYear / 4 - marchYear / 100 + marchYear / 400
        let dayOfYear = (153 * marchMonth + 2) / 5 + day - 1
        return marchYear * 365 + leapDays + dayOfYear - 719_468
    }
}
