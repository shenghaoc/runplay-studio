import Foundation
import RunPlayCore

/// The ISO 8601 timestamp rule that GPX and TCX import share.
///
/// Text with a decimal point is read with fractional seconds first, then
/// without them; other text is read without them. `ISO8601DateFormatter` is
/// not documented as thread-safe, so one lock guards both formatters.
///
/// Most files write every point's time as `2026-12-17T05:30:00Z`, and
/// `ISO8601DateFormatter` takes about 0.15 ms to read one, most of an import.
/// That form is read by `LibraryDateParser`, which gives the formatter's date
/// for it; every other string goes to the formatters.
enum XMLWorkoutTimestampParser {
    nonisolated(unsafe) private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let standardFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let lock = NSLock()

    static func date(from string: String) -> Date? {
        LibraryDateParser.parseEncoderForm(string) ?? formatterDate(from: string)
    }

    /// The date that the formatters give, for any string.
    static func formatterDate(from string: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if string.contains(".") {
            return fractionalFormatter.date(from: string) ?? standardFormatter.date(from: string)
        }
        return standardFormatter.date(from: string)
    }
}

/// How often a GPX or TCX parse looks for cancellation of its task.
enum XMLWorkoutParseCancellation {
    /// Trackpoints between two checks. The first trackpoint is checked.
    static let trackpointStride = 1_024
}
