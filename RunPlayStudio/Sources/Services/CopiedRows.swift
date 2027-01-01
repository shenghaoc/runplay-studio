import Foundation
import RunPlayCore

/// What Edit > Copy puts on the clipboard for the selected rows of a table:
/// one text with a header row, in table order. Empty without a selected row,
/// which disables the command.
enum CopiedRows {
    static func splits(_ splits: [RunSplit], selection: Set<RunSplit.ID>) -> [String] {
        text(ExportService().splitsTable(splits.filter { selection.contains($0.id) }))
    }

    static func recordedLaps(_ laps: [RecordedLap], selection: RecordedLap.ID?) -> [String] {
        text(ExportService().recordedLapsTable(laps.filter { $0.id == selection }))
    }

    static func runs(_ entries: [WorkoutLibraryEntry], selection: Set<WorkoutLibraryEntry.ID>) -> [String] {
        text(ExportService().libraryRunsTable(entries.filter { selection.contains($0.id) }))
    }

    private static func text(_ table: ExportTable) -> [String] {
        table.rows.isEmpty ? [] : [table.tabSeparatedText]
    }
}
