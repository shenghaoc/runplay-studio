import Foundation

/// Rows of plain values under a header, as a CSV file or as text to paste.
public struct ExportTable: Equatable, Sendable {
    public let header: [String]
    public let rows: [[String]]

    var csv: String {
        ([header] + rows).map(CSVRow.joined).joined(separator: "\n") + "\n"
    }

    /// Tab-separated lines, which a spreadsheet pastes into cells. A tab or a
    /// line break inside a value becomes a space, and a value that a
    /// spreadsheet would run as a formula is marked as text, as in the CSV.
    public var tabSeparatedText: String {
        ([header] + rows).map { row in
            row.map { CSVRow.markedAsText($0.replacing(/\r\n|[\t\n\v\f\r\u{85}\u{2028}\u{2029}]/, with: " ")) }
                .joined(separator: "\t")
        }.joined(separator: "\n")
    }
}

extension ExportService {
    /// Runs of the library, one row each, with the names of their tags.
    public func libraryRunsTable(_ runs: [WorkoutLibraryEntry], timeZone: TimeZone = .current) -> ExportTable {
        let date = Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: timeZone)
            .year().month().day().time(includingFractionalSeconds: false)
        func measured(_ value: Double) -> String { value > 0 ? DisplayFormatter.formatNumber(value) : "" }
        return ExportTable(
            header: ["Date", "Name", "Tags", "Distance_km", "Active_Pace_min_km", "Elapsed_Duration_s", "Source", "Device"],
            rows: runs.map { entry in
                [
                    entry.startDate?.formatted(date) ?? "",
                    entry.displayName,
                    entry.tagNames.joined(separator: ", "),
                    measured(entry.totalDistanceMeters / 1000),
                    measured(entry.activePaceSecondsPerKilometer / 60),
                    measured(entry.totalElapsedSeconds),
                    entry.source.displayName,
                    entry.deviceName ?? "",
                ]
            }
        )
    }
}
