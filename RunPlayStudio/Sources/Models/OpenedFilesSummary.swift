import Foundation

/// What became of the files that were opened together, by file name.
struct OpenedFilesSummary {
    var imported: [String] = []
    var duplicates: [String] = []
    /// Cancelled, or a review closed without importing.
    var notImported: [String] = []
    var unsupported: [String] = []
    var failures: [(filename: String, message: String)] = []
    /// How many of the files had a review that ended in its own report.
    var shownReportCount = 0

    var fileCount: Int {
        imported.count + duplicates.count + notImported.count + unsupported.count + failures.count
    }

    var hasFailures: Bool {
        !unsupported.isEmpty || !failures.isEmpty
    }

    /// The text of the alert: every result, with the reason of each failure.
    var message: String {
        let reasons = failures.map { failure in
            failure.message.contains(failure.filename)
                ? failure.message
                : studioLocalized("\(failure.filename): \(failure.message)")
        }
        return (results + reasons).joined(separator: "\n\n")
    }

    /// The announcement: every result, without the reasons.
    var spokenMessage: String {
        guard !failures.isEmpty else { return results.joined(separator: " ") }
        let failed = studioLocalized("Could not import \(Self.list(failures.map(\.filename))).")
        return (results + [failed]).joined(separator: " ")
    }

    private var results: [String] {
        var lines: [String] = []
        if !imported.isEmpty {
            lines.append(studioLocalized("Imported \(imported.count) files."))
        }
        if !duplicates.isEmpty {
            lines.append(studioLocalized("Already in your library: \(Self.list(duplicates))."))
        }
        if !notImported.isEmpty {
            lines.append(studioLocalized("Closed without importing: \(Self.list(notImported))."))
        }
        if !unsupported.isEmpty {
            lines.append(studioLocalized(
                "Not a GPX, TCX, FIT, JSON or ZIP file: \(Self.list(unsupported))."
            ))
        }
        return lines
    }

    private static func list(_ filenames: [String]) -> String {
        filenames.formatted(.list(type: .and))
    }
}
