import Foundation

/// Extracts the literal UTC offset encoded in an ISO 8601 timestamp string.
///
/// Calendar features place a run on its recorded local date, so importers
/// capture the offset exactly as the source wrote it: `Z` is offset `0`,
/// `+09:00` is `32_400`, `-05:00` is `-18_000`. Files whose timestamps carry
/// no zone designator — none of the supported text formats, which all require
/// one — yield `nil` and the app falls back to the system zone. FIT logs UTC
/// instants only and records no offset.
enum WorkoutTimestampOffsetScanner {
    /// Offset in seconds east of Greenwich, or `nil` when the text is not a
    /// timestamp with one. Accepts `Z`/`z` and `±HH:MM`, `±HHMM`, `±HH` tails.
    static func utcOffsetSeconds(inISO8601Text text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? DateComponents.ISO8601FormatStyle().parse(text))?.timeZone?.secondsFromGMT()
    }
}
