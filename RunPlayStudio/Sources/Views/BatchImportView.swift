import RunPlayCore
import SwiftUI

/// The one import screen for a Strava archive, a FIT file with several runs,
/// an Apple Health export and Garmin Connect: what the source holds, then progress, then a
/// short report.
struct BatchImportView: View {
    let session: BatchImportSession
    let onImport: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.large) {
            switch session.phase {
            case .reviewing: review
            case .importing: progress
            case .report: report
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(width: 420)
    }

    // MARK: - Review

    @ViewBuilder
    private var review: some View {
        let counts = session.counts
        header(title: Text("\(counts.newCount) new runs"))
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
            count(Text("Already imported"), counts.alreadyImportedCount)
            count(Text("Possible duplicates"), counts.possibleDuplicateCount)
            count(Text("Could not be read"), counts.unreadableCount)
        }
        Text("Import adds the new runs. It skips duplicates and possible duplicates.")
            .font(AppDesign.Typography.secondary)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Import", action: onImport)
                .keyboardShortcut(.defaultAction)
                .disabled(counts.newCount == 0)
        }
    }

    private func header(title: Text) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            title
                .font(AppDesign.Typography.heading2)
                .accessibilityAddTraits(.isHeader)
            Text(session.fileName)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func count(_ title: Text, _ value: Int) -> some View {
        if value > 0 {
            LabeledContent {
                Text(value, format: .number).monospacedDigit()
            } label: {
                title
            }
        }
    }

    // MARK: - Progress

    @ViewBuilder
    private var progress: some View {
        let progress = session.progress
        ProgressView(value: Double(progress.completedCount), total: Double(max(progress.totalCount, 1))) {
            // The run being read, not the last one that finished.
            Text("Importing \(min(progress.completedCount + 1, progress.totalCount)) of \(progress.totalCount)…")
        }
        .accessibilityLabel("Import progress")
        HStack {
            Spacer()
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .help("Cancel the import and leave your library unchanged")
        }
    }

    // MARK: - Report

    @ViewBuilder
    private var report: some View {
        let report = session.report ?? WorkoutBatchImportReport()
        header(title: Text(Self.title(of: report)))
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            // By position: two runs can fail with the same name and reason.
            let lines = Self.lines(of: report, correctsElevation: session.correctsElevation)
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index]).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Spacer()
            Button("Done", action: onDone)
                .keyboardShortcut(.defaultAction)
        }
    }

    /// The runs are in the library only after the commit, so a cancelled or
    /// failed import never says "Imported".
    static func title(of report: WorkoutBatchImportReport) -> String {
        if report.importedCount > 0 || !(hasFailed(report) || report.wasCancelled) {
            return studioLocalized("Imported \(report.importedCount) runs")
        }
        return report.wasCancelled ? studioLocalized("Import Cancelled") : studioLocalized("Import Failed")
    }

    private static func hasFailed(_ report: WorkoutBatchImportReport) -> Bool {
        report.commitFailed || report.stopReason != nil
    }

    /// The sentences of the report: what was skipped, what failed and why, and
    /// the elevation correction.
    static func lines(of report: WorkoutBatchImportReport, correctsElevation: Bool) -> [String] {
        var lines: [String] = []
        let wasSaved = report.importedCount > 0
        if let error = report.errorMessage { lines.append(error) }
        if let reason = report.stopReason {
            lines.append(reason)
            lines.append(studioLocalized("\(report.untriedCount) runs were not downloaded. Import again to get them."))
        }
        if !wasSaved, hasFailed(report) || report.wasCancelled {
            lines.append(studioLocalized("Nothing was saved. Your library was left unchanged."))
        }
        if report.skippedCount > 0 {
            lines.append(studioLocalized("\(report.skippedCount) runs were already in your library."))
        }
        if wasSaved, report.withoutRouteCount > 0 {
            lines.append(studioLocalized("\(report.withoutRouteCount) runs were imported without a route."))
        }
        let unreadableCount = report.unreadableInScanCount + report.failures.count
        if unreadableCount > 0 {
            lines.append(studioLocalized("\(unreadableCount) runs could not be read."))
            lines += report.failures.prefix(5).map { studioLocalized("\($0.name): \($0.reason)") }
        }
        if wasSaved, correctsElevation,
           let elevation = DEMElevationCorrection.batchImportSummary(report.elevationCorrections) {
            lines.append(elevation)
        }
        return lines
    }
}

/// An archive is scanned before the import screen can show what it holds. The
/// scan can be cancelled.
struct BatchImportScanView: View {
    let filename: String
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: AppDesign.Spacing.large) {
            ProgressView("Scanning \(filename)…")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
                .help("Cancel the scan and leave your library unchanged")
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 360)
    }
}
