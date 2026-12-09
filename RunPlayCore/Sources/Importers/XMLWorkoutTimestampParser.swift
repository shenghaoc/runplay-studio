import Foundation

/// The ISO 8601 timestamp rule that GPX and TCX import share.
///
/// Text with a decimal point is read with fractional seconds first, then
/// without them; other text is read without them. `ISO8601DateFormatter` is
/// not documented as thread-safe, so one lock guards both formatters.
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
        lock.lock()
        defer { lock.unlock() }
        if string.contains(".") {
            return fractionalFormatter.date(from: string) ?? standardFormatter.date(from: string)
        }
        return standardFormatter.date(from: string)
    }
}
