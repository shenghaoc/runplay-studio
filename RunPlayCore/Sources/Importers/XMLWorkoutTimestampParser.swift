import Foundation

/// The ISO 8601 timestamp rule that GPX and TCX import share.
///
/// Text with a decimal point is read with fractional seconds first, then
/// without them; other text is read without them.
///
/// Most files write every point's time as `2026-12-17T05:30:00Z`. That form is
/// read by `LibraryDateParser`, which gives the format style's date for it
/// without a calendar: `Date.ISO8601FormatStyle` parses contend on shared
/// calendar state when several imports run at once. Every other string goes
/// to the format style.
enum XMLWorkoutTimestampParser {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standard = Date.ISO8601FormatStyle()

    static func date(from string: String) -> Date? {
        LibraryDateParser.parseEncoderForm(string) ?? formatStyleDate(from: string)
    }

    /// The date that the format styles give, for any string.
    static func formatStyleDate(from string: String) -> Date? {
        if string.contains("."), let date = try? fractional.parse(string) {
            return date
        }
        return try? standard.parse(string)
    }
}

/// How often a GPX or TCX parse looks for cancellation of its task.
enum XMLWorkoutParseCancellation {
    /// Trackpoints between two checks. The first trackpoint is checked.
    static let trackpointStride = 1_024
}
