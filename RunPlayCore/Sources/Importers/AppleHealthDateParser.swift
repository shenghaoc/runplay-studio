import Foundation

/// A parsed Apple Health timestamp: the instant and the UTC offset the source
/// literally wrote.
///
/// The offset is kept separately because calendar features place a run on its
/// **recorded local date**, not its UTC date. `WorkoutMetadata.recordedUTCOffsetSeconds`
/// carries it into `WorkoutTrendsAggregator.bucketingTimeZone`. One instant seen
/// from two zones is two different local days, so the instant alone cannot
/// recover the bucket the run belongs in.
struct AppleHealthTimestamp: Equatable, Sendable {
    /// The instant, in absolute terms.
    var date: Date

    /// Offset in seconds east of Greenwich, exactly as written (`+0800` is
    /// `28_800`, `-0500` is `-18_000`, `+0000` is `0`). Matches the convention
    /// `WorkoutTimestampOffsetScanner` already establishes.
    var utcOffsetSeconds: Int
}

/// Parses the timestamp shape Apple Health writes into `export.xml`.
///
/// Measured over 253 `Workout@startDate` values in a real export, every one is
/// exactly 25 characters, uses a **space** between date and time, carries no
/// fractional seconds, and never ends in `Z`: `yyyy-MM-dd HH:mm:ss ±hhmm`.
/// That is ISO 8601 with a space for both the date-time separator and before
/// the zone, which `Date.ISO8601FormatStyle` reads with a space separator and
/// no colon in the offset.
///
/// Parsing and writing back takes about 0.7 µs a timestamp on one core,
/// against about 0.06 µs for the integer parser it replaced: about 0.65 s
/// more per million timestamps. A real export carries 3.15M `Record`
/// elements, and each heart-rate record has two timestamps. The style reads
/// the instant only; the offset is the last five characters, read here.
enum AppleHealthDateParser {

    private static let style = Date.ISO8601FormatStyle(
        dateTimeSeparator: .space,
        timeZoneSeparator: .omitted
    )

    /// Exact byte count of one timestamp: 19 for `yyyy-MM-dd HH:mm:ss`, one
    /// space, and 5 for `±hhmm`.
    private static let fieldLength = 25

    /// Parses one timestamp, or returns `nil` when it is not exactly
    /// `yyyy-MM-dd HH:mm:ss ±hhmm` naming a real date and time.
    ///
    /// The format style alone is too lenient for this: it reads a prefix and
    /// ignores what follows, and it rolls an impossible date or time over
    /// (29 February of a common year becomes 1 March, `24:00:00` the next
    /// day). So the length is fixed, and the parsed instant must write back
    /// as the same local date and time.
    static func parse(_ text: String) -> AppleHealthTimestamp? {
        let written = text.utf8
        guard written.count == fieldLength,
              let offset = utcOffsetSeconds(endingText: text),
              written.dropFirst(19).first == UInt8(ascii: " "),
              let date = try? style.parse(text)
        else { return nil }
        // The style writes in UTC, so the shifted instant gives the local fields.
        let local = style.format(date.addingTimeInterval(TimeInterval(offset)))
        guard local.utf8.prefix(19).elementsEqual(written.prefix(19)) else { return nil }
        return AppleHealthTimestamp(date: date, utcOffsetSeconds: offset)
    }

    /// Reads the `±hhmm` offset that ends `text`. The hour and minute ranges
    /// match `WorkoutTimestampOffsetScanner`, so both agree on what an offset
    /// can be.
    private static func utcOffsetSeconds(endingText text: String) -> Int? {
        let zone = Array(text.utf8.suffix(5))
        guard zone.count == 5, zone[0] == UInt8(ascii: "+") || zone[0] == UInt8(ascii: "-"),
              zone.dropFirst().allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
        else { return nil }
        let digits = zone.dropFirst().map { Int($0 - UInt8(ascii: "0")) }
        let hours = digits[0] * 10 + digits[1]
        let minutes = digits[2] * 10 + digits[3]
        guard hours < 24, minutes < 60 else { return nil }
        let magnitude = hours * 3_600 + minutes * 60
        return zone[0] == UInt8(ascii: "-") ? -magnitude : magnitude
    }
}
