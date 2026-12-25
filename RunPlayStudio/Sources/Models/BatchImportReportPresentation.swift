import Foundation
import RunPlayCore

/// What the Strava archive and multi-session FIT report sheets say about a
/// finished pass.
///
/// The sheets lay out these values; they do not derive them, so the wording of a
/// cancelled import can be tested without a window. The Apple Health sheet keeps
/// its own presentation (`AppleHealthImportSummary`) and shares only the
/// cancelled notice, so the three sheets state a cancel in the same words.
enum BatchImportReportPresentation {

    /// What a cancelled pass guarantees. The batch seam rolls back everything a
    /// cancelled pass staged, so this holds however far the pass had got.
    static let cancelledNotice = studioLocalized("Nothing was saved. Your library was left unchanged.")

    // MARK: - Strava archive

    static func archiveTitle(for report: WorkoutBatchImportReport) -> String {
        if report.commitFailed { return studioLocalized("Import Incomplete") }
        if report.wasCancelled { return studioLocalized("Import Cancelled") }
        return studioLocalized("Import Complete")
    }

    static func archiveNotice(for report: WorkoutBatchImportReport) -> String? {
        notice(wasCancelled: report.wasCancelled, commitFailed: report.commitFailed)
    }

    /// The label for one activity row of an archive report, under the same rule
    /// as `fitItemLabel`: "Ready" describes the review, not the result.
    static func archiveItemLabel(
        _ item: WorkoutBatchImportItemResult,
        in report: WorkoutBatchImportReport
    ) -> String {
        guard item.status == .ready else { return item.status.userFacingSummary }
        return archiveStagedItemsWereRolledBack(in: report)
            ? studioLocalized("Not saved")
            : studioLocalized("Imported")
    }

    // MARK: - Multi-session FIT

    static func fitTitle(for report: FITSessionBatchImportReport) -> String {
        if report.commitFailed { return studioLocalized("Import Failed") }
        if report.wasCancelled { return studioLocalized("Import Cancelled") }
        return studioLocalized("Import Complete")
    }

    static func fitNotice(for report: FITSessionBatchImportReport) -> String? {
        notice(wasCancelled: report.wasCancelled, commitFailed: report.commitFailed)
    }

    /// The label for one session row of a FIT report.
    ///
    /// A session that staged cleanly is only "Imported" when the pass committed.
    /// A cancelled pass rolled it back exactly as a failed commit does, so the
    /// row reads "Not saved", never "Imported".
    static func fitItemLabel(
        _ item: FITSessionImportItemResult,
        in report: FITSessionBatchImportReport
    ) -> String {
        item.reportLabel(commitFailed: fitStagedSessionsWereRolledBack(in: report))
    }

    /// Whether the pass left its staged sessions unsaved. A failed commit and a
    /// cancel both roll them back, so neither may describe a session as
    /// imported: the row label and the elevation detail under it both ask this.
    static func fitStagedSessionsWereRolledBack(in report: FITSessionBatchImportReport) -> Bool {
        report.commitFailed || report.wasCancelled
    }

    // MARK: - Elevation

    /// The elevation line of an archive report. A cancelled pass rolled its runs
    /// back exactly as a failed commit does, so it states no elevation for them:
    /// a line about corrected runs would contradict "Nothing was saved".
    static func archiveElevationSummary(
        for report: WorkoutBatchImportReport,
        correctsElevation: Bool
    ) -> String? {
        DEMImportReportText.summary(
            records: report.items.filter { $0.status == .ready }.map(\.elevationCorrection),
            correctsElevation: correctsElevation,
            commitFailed: archiveStagedItemsWereRolledBack(in: report)
        )
    }

    /// The elevation detail under one archive row, only for a run that was saved.
    static func archiveItemElevationDetail(
        _ item: WorkoutBatchImportItemResult,
        in report: WorkoutBatchImportReport,
        correctsElevation: Bool
    ) -> String? {
        guard item.status == .ready, !archiveStagedItemsWereRolledBack(in: report) else { return nil }
        return DEMImportReportText.itemDetail(item.elevationCorrection, correctsElevation: correctsElevation)
    }

    /// The elevation line of a FIT report, under the same rule.
    static func fitElevationSummary(
        for report: FITSessionBatchImportReport,
        correctsElevation: Bool
    ) -> String? {
        DEMImportReportText.summary(
            records: report.items.filter { $0.status == .ready }.map(\.elevationCorrection),
            correctsElevation: correctsElevation,
            commitFailed: fitStagedSessionsWereRolledBack(in: report)
        )
    }

    /// Whether an archive pass left its staged runs unsaved, as for a FIT pass.
    private static func archiveStagedItemsWereRolledBack(in report: WorkoutBatchImportReport) -> Bool {
        report.commitFailed || report.wasCancelled
    }

    // MARK: - Shared

    /// A failed commit is the louder outcome, so it is never softened by a
    /// cancel notice.
    private static func notice(wasCancelled: Bool, commitFailed: Bool) -> String? {
        wasCancelled && !commitFailed ? cancelledNotice : nil
    }
}
