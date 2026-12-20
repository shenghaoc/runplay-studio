import Foundation
import Synchronization
import RunPlayCore

/// The ISO 8601 timestamp rule that GPX and TCX import share.
///
/// Text with a decimal point is read with fractional seconds first, then
/// without them; other text is read without them. `ISO8601DateFormatter` is
/// not `Sendable`, so one mutex guards both formatters.
///
/// Most files write every point's time as `2026-12-17T05:30:00Z`, and
/// `ISO8601DateFormatter` takes about 0.15 ms to read one, most of an import.
/// That form is read by `LibraryDateParser`, which gives the formatter's date
/// for it; every other string goes to the formatters.
enum XMLWorkoutTimestampParser {
    private static let formatters = Mutex((
        fractional: makeFormatter([.withInternetDateTime, .withFractionalSeconds]),
        standard: makeFormatter([.withInternetDateTime])
    ))

    private static func makeFormatter(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = options
        return formatter
    }

    static func date(from string: String) -> Date? {
        LibraryDateParser.parseEncoderForm(string) ?? formatterDate(from: string)
    }

    /// The date that the formatters give, for any string.
    static func formatterDate(from string: String) -> Date? {
        formatters.withLock { formatters in
            if string.contains(".") {
                return formatters.fractional.date(from: string) ?? formatters.standard.date(from: string)
            }
            return formatters.standard.date(from: string)
        }
    }
}

/// How often a GPX or TCX parse looks for cancellation of its task.
enum XMLWorkoutParseCancellation {
    /// Trackpoints between two checks. The first trackpoint is checked.
    static let trackpointStride = 1_024
}
