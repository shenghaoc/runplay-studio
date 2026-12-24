import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// What the Strava archive and multi-session FIT report sheets say about a
/// finished pass, with a cancelled pass as the case that matters: it must read
/// as cancelled, say nothing was saved, and never call a rolled-back session
/// imported.
@Suite struct BatchImportReportPresentationTests {

    private func stagedSession(status: FITSessionCandidateStatus = .ready) -> FITSessionImportItemResult {
        FITSessionImportItemResult(
            candidateID: "session-0",
            sourceIndex: 0,
            sessionName: "Morning run",
            status: status,
            importedWorkoutID: status == .ready ? UUID() : nil
        )
    }

    // MARK: - Notice

    @Test func testTheCancelledNoticeSaysNothingWasSaved() {
        #expect(BatchImportReportPresentation.cancelledNotice.contains("Nothing was saved"))
        #expect(BatchImportReportPresentation.cancelledNotice.contains("unchanged"))
    }

    // MARK: - Strava archive

    @Test func testACancelledArchiveReportIsTitledCancelledAndStatesNothingWasSaved() {
        let report = WorkoutBatchImportReport(wasCancelled: true)

        #expect(BatchImportReportPresentation.archiveTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.archiveNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )
    }

    @Test func testAnArchiveReportKeepsItsOtherTitlesAndCarriesNoCancelNotice() {
        let completed = WorkoutBatchImportReport(importedWorkoutIDs: [UUID()])
        #expect(BatchImportReportPresentation.archiveTitle(for: completed) == "Import Complete")
        #expect(BatchImportReportPresentation.archiveNotice(for: completed) == nil)

        let failed = WorkoutBatchImportReport(commitFailed: true, errorMessage: "disk full")
        #expect(BatchImportReportPresentation.archiveTitle(for: failed) == "Import Incomplete")
        #expect(BatchImportReportPresentation.archiveNotice(for: failed) == nil)
    }

    /// "Ready" is the review's word. After the pass a run is in the library, or
    /// it is not.
    @Test func testAnArchiveRowSaysWhatHappenedToTheRun() {
        func item(_ status: WorkoutArchiveCandidateStatus) -> WorkoutBatchImportItemResult {
            WorkoutBatchImportItemResult(
                candidateID: "run-0", archiveRelativePath: "activities/1.gpx", activityName: "Morning run",
                status: status, detail: nil, importedWorkoutID: status == .ready ? UUID() : nil
            )
        }
        func label(_ status: WorkoutArchiveCandidateStatus, _ report: WorkoutBatchImportReport) -> String {
            BatchImportReportPresentation.archiveItemLabel(item(status), in: report)
        }
        #expect(label(.ready, WorkoutBatchImportReport()) == "Imported")
        #expect(label(.ready, WorkoutBatchImportReport(wasCancelled: true)) == "Not saved")
        #expect(label(.ready, WorkoutBatchImportReport(commitFailed: true)) == "Not saved")
        #expect(
            label(.noGPSRoute, WorkoutBatchImportReport()) == WorkoutArchiveCandidateStatus.noGPSRoute.userFacingSummary
        )
    }

    // MARK: - Multi-session FIT

    @Test func testACancelledFITReportIsTitledCancelledAndStatesNothingWasSaved() {
        let report = FITSessionBatchImportReport(wasCancelled: true)

        #expect(BatchImportReportPresentation.fitTitle(for: report) == "Import Cancelled")
        #expect(
            BatchImportReportPresentation.fitNotice(for: report) == BatchImportReportPresentation.cancelledNotice
        )
    }

    @Test func testAFITReportKeepsItsOtherTitlesAndCarriesNoCancelNotice() {
        let completed = FITSessionBatchImportReport(importedWorkoutIDs: [UUID()])
        #expect(BatchImportReportPresentation.fitTitle(for: completed) == "Import Complete")
        #expect(BatchImportReportPresentation.fitNotice(for: completed) == nil)

        let failed = FITSessionBatchImportReport(commitFailed: true, errorMessage: "disk full")
        #expect(BatchImportReportPresentation.fitTitle(for: failed) == "Import Failed")
        #expect(BatchImportReportPresentation.fitNotice(for: failed) == nil)
    }

    @Test func testACancelledFITReportNeverCallsARolledBackSessionImported() {
        let item = stagedSession()

        let committed = FITSessionBatchImportReport(items: [item], importedWorkoutIDs: [UUID()])
        #expect(BatchImportReportPresentation.fitItemLabel(item, in: committed) == "Imported")

        let cancelled = FITSessionBatchImportReport(items: [item], wasCancelled: true)
        #expect(BatchImportReportPresentation.fitItemLabel(item, in: cancelled) == "Not saved")

        let failed = FITSessionBatchImportReport(items: [item], commitFailed: true)
        #expect(BatchImportReportPresentation.fitItemLabel(item, in: failed) == "Not saved")
    }

    @Test func testAFITRowThatWasNeverStagedKeepsItsOwnReasonInACancelledReport() {
        let duplicate = stagedSession(status: .duplicate)
        let cancelled = FITSessionBatchImportReport(items: [duplicate], wasCancelled: true)

        #expect(
            BatchImportReportPresentation.fitItemLabel(duplicate, in: cancelled) == FITSessionCandidateStatus.duplicate.userFacingSummary
        )
    }

    // MARK: - Elevation

    /// A cancelled pass saved nothing, so neither sheet states the elevation of
    /// the runs it rolled back, while a committed pass still does.
    @Test func testACancelledPassStatesNoElevationForItsRolledBackRuns() {
        let applied = DEMElevationCorrection(outcome: .applied, tileSet: nil, correctedAt: Date())
        let run = WorkoutBatchImportItemResult(
            candidateID: "run-0",
            archiveRelativePath: "activities/1.gpx",
            activityName: "Morning run",
            status: .ready,
            detail: nil,
            importedWorkoutID: UUID(),
            elevationCorrection: applied
        )
        let cancelled = WorkoutBatchImportReport(items: [run], wasCancelled: true)
        let committed = WorkoutBatchImportReport(items: [run], importedWorkoutIDs: [UUID()])

        #expect(BatchImportReportPresentation.archiveElevationSummary(for: cancelled, correctsElevation: true) == nil)
        #expect(BatchImportReportPresentation.archiveItemElevationDetail(
            run, in: cancelled, correctsElevation: true
        ) == nil)
        #expect(BatchImportReportPresentation.archiveElevationSummary(for: committed, correctsElevation: true) != nil)
        #expect(BatchImportReportPresentation.archiveItemElevationDetail(
            run, in: committed, correctsElevation: true
        ) != nil)

        var session = stagedSession()
        session.elevationCorrection = applied
        #expect(BatchImportReportPresentation.fitElevationSummary(
            for: FITSessionBatchImportReport(items: [session], wasCancelled: true), correctsElevation: true
        ) == nil)
        #expect(BatchImportReportPresentation.fitElevationSummary(
            for: FITSessionBatchImportReport(items: [session], importedWorkoutIDs: [UUID()]), correctsElevation: true
        ) != nil)
    }
}
