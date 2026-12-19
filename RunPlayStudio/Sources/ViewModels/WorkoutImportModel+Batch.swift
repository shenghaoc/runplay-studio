import Foundation
import RunPlayCore
import RunPlayPlatform
import SwiftUI

// Batch import (Strava archive + multi-session FIT + Apple Health export).
// Members used by these flows are module-internal so the per-source
// extensions can share one lifecycle: the Apple Health sheet installs its
// state in `WorkoutImportModel+AppleHealth.swift` and reuses the helpers
// below.

extension WorkoutImportModel {

    // MARK: - Strava Archive Import

    /// Opens the review for a recognized export, or reports an unrecognized
    /// one; a cancelled scan only ends. Releases the file access unless the
    /// review takes it over.
    private func finishArchiveScan(_ result: WorkoutArchiveScanResult, archiveURL url: URL, securityScoped accessing: Bool) {
        guard !Task.isCancelled else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            host?.operationState = .idle
            return
        }
        if !result.isRecognizedStravaExport {
            if accessing { url.stopAccessingSecurityScopedResource() }
            host?.operationState = .idle
            let message = result.rejectionMessage
                ?? studioLocalized("This ZIP does not appear to be a supported Strava bulk export.")
            host?.presentError(message)
            announcementPolicy.handle(
                .importFailed(message: host?.errorMessage ?? studioLocalized("Unsupported archive."))
            )
            return
        }
        archiveSession = ArchiveImportSession(
            archiveURL: url,
            scanResult: result,
            securityScoped: accessing
        )
        host?.operationState = .idle
    }

    /// Begin scanning a user-selected Strava bulk-export ZIP.
    func beginArchiveImport(from url: URL) {
        // Mutual exclusion with multi-session FIT review / import and with the
        // Apple Health review (same as `importWorkout` guarding `archiveSession`).
        guard host?.operationState == .idle,
              archiveSession == nil,
              fitSessionImportSession == nil,
              appleHealthSession == nil
        else { return }
        guard let archiveService, storeActor != nil else {
            host?.presentError(studioLocalized("Archive import is unavailable in this session."))
            return
        }

        let accessing = url.startAccessingSecurityScopedResource()
        let filename = url.lastPathComponent
        host?.operationState = .scanningArchive(filename: filename)

        archiveTask?.cancel()
        archiveTask = Task(name: "scanArchive") { [weak self] in
            guard let self else { return }
            do {
                let existing = self.host?.workouts ?? []
                let result = try await archiveService.scanArchive(
                    at: url,
                    existingWorkouts: existing
                ) { _ in }
                self.finishArchiveScan(result, archiveURL: url, securityScoped: accessing)
            } catch is CancellationError {
                if accessing { url.stopAccessingSecurityScopedResource() }
                self.host?.operationState = .idle
            } catch {
                if accessing { url.stopAccessingSecurityScopedResource() }
                self.host?.operationState = .idle
                self.host?.presentError(error.localizedDescription)
                self.announcementPolicy.handle(
                    .importFailed(message: error.localizedDescription)
                )
            }
        }
    }

    /// Import currently selected archive candidates.
    func confirmArchiveImport() {
        guard let session = archiveSession,
              let archiveService,
              let storeActor,
              session.phase == .reviewing,
              !session.selectedIDs.isEmpty else { return }

        host?.operationState = .importingArchive
        session.phase = .importing
        session.progress = WorkoutBatchImportProgress(
            phase: .importing,
            totalCount: session.selectedIDs.count
        )

        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: Array(session.selectedIDs),
            candidates: session.scanResult.candidates
        )
        let archiveURL = session.archiveURL
        let existing = host?.workouts ?? []
        let completedName = session.archiveName
        let elevationCorrection = self.elevationCorrection.demImportCorrection
        session.correctsElevation = elevationCorrection != nil

        archiveTask?.cancel()
        archiveTask = Task(name: "importArchive") { [weak self] in
            guard let self else { return }
            do {
                let report = try await Signposts.batchImport(itemCount: selection.selectedCandidates.count) {
                    try await archiveService.importCandidates(
                        selection,
                        from: archiveURL,
                        existingWorkouts: existing,
                        storeActor: storeActor,
                        elevationCorrection: elevationCorrection
                    ) { progress in
                        await MainActor.run {
                            self.archiveSession?.progress = progress
                        }
                    }
                }

                await self.finishBatchSheetImport(
                    wasCancelled: report.wasCancelled,
                    commitFailed: report.commitFailed,
                    importedCount: report.importedCount,
                    errorMessage: report.errorMessage,
                    completedName: completedName,
                    commitFailedFallback: studioLocalized("Could not save imported workouts."),
                    storeActor: storeActor,
                    applyReport: { message in
                        session.report = report
                        session.phase = .report
                        if let message { session.errorMessage = message }
                    },
                    onLoadFailure: { message in session.errorMessage = message }
                )
            } catch is CancellationError {
                // Cancelled before the service could return its own report.
                self.finishBatchSheetTaskCancellation(applyReport: {
                    session.report = WorkoutBatchImportReport(wasCancelled: true)
                    session.phase = .report
                })
            } catch {
                self.finishBatchSheetTaskError(
                    message: error.localizedDescription,
                    applyReport: {
                        session.report = WorkoutBatchImportReport(
                            commitFailed: true,
                            errorMessage: error.localizedDescription
                        )
                        session.phase = .report
                        session.errorMessage = error.localizedDescription
                    }
                )
            }
        }
    }

    /// Cancel an in-progress archive scan or import.
    func cancelArchiveImport() {
        cancelBatchSheet(
            task: &archiveTask,
            phase: archiveSession.map {
                switch $0.phase {
                case .reviewing: return .reviewing
                case .importing: return .importing
                case .report: return .report
                }
            },
            dismissSession: { archiveSession = nil }
        )
    }

    /// Dismiss the archive sheet after a completed report.
    func dismissArchiveSession() {
        archiveSession = nil
        host?.operationState = .idle
    }

    /// Open the most recently imported workout from the archive report.
    func viewMostRecentImportedRun() {
        guard let report = archiveSession?.report,
              let id = report.selectedWorkoutID,
              host?.workout(id: id) != nil else {
            dismissArchiveSession()
            return
        }
        dismissArchiveSession()
        host?.openWorkout(id: id, persistSelection: true, then: nil)
    }

    /// Open personal heatmap after archive import.
    func openHeatmapAfterArchiveImport() {
        dismissArchiveSession()
        host?.showPersonalHeatmap()
    }


    // MARK: - Multi-session FIT import

    /// Scan a FIT file and, when it holds several sessions, open the review
    /// sheet instead of importing directly.
    ///
    /// - Returns: `true` when the caller must stop, either because the review
    ///   sheet is now presented or because the scan was cancelled or rejected
    ///   the file outright. `false` means "continue with the direct import",
    ///   which also produces the canonical parse-error message for a container
    ///   the FIT parser cannot read at all.
    func presentFITSessionReviewIfNeeded(from url: URL) async -> Bool {
        switch await presentFITSessionReview(from: url) {
        case .presented, .rejected: return true
        case .notNeeded, .unreadable: return false
        }
    }

    /// Why the FIT review sheet did or did not open for a file.
    enum FITSessionReviewPresentation {
        /// The sheet opened, or the scan was cancelled.
        case presented
        /// The scan refused the file (it cannot be read, is too large, or
        /// has too many sessions). The message is already shown.
        case rejected(String)
        /// The file has at most one session and takes the direct path.
        case notNeeded
        /// The file could not be read as FIT.
        case unreadable(WorkoutImportError?)
    }

    func presentFITSessionReview(from url: URL) async -> FITSessionReviewPresentation {
        guard let fitSessionService else { return .notNeeded }

        let filename = url.lastPathComponent
        host?.operationState = .scanningFITFile(filename: filename)
        let existing = host?.workouts ?? []

        do {
            let result = try await fitSessionService.scanFITFile(
                at: url,
                existingWorkouts: existing
            ) { _ in }
            try Task.checkCancellation()

            guard result.routing == .review else {
                // Legacy sessionless files and ordinary one-session files keep
                // the existing direct-import flow — no sheet.
                host?.operationState = .idle
                return .notNeeded
            }

            // The sheet owns security-scoped access for its whole lifetime.
            let accessing = url.startAccessingSecurityScopedResource()
            fitSessionImportSession = FITSessionImportSession(
                fileURL: url,
                scanResult: result,
                securityScoped: accessing
            )
            host?.operationState = .idle
            return .presented
        } catch is CancellationError {
            host?.operationState = .idle
            announcementPolicy.handle(.importCancelled)
            return .presented
        } catch let error as FITSessionImportError {
            host?.operationState = .idle
            host?.presentError(error.localizedDescription)
            announcementPolicy.handle(.importFailed(message: error.localizedDescription))
            return .rejected(error.localizedDescription)
        } catch {
            // Parsing problems fall through so the single-file importer reports
            // them with its established wording.
            host?.operationState = .idle
            return .unreadable(error as? WorkoutImportError)
        }
    }

    /// Import the sessions currently selected in the FIT review sheet.
    func confirmFITSessionImport() {
        guard let session = fitSessionImportSession,
              let fitSessionService,
              let storeActor,
              session.phase == .reviewing,
              !session.selectedIDs.isEmpty
        else {
            return
        }

        host?.operationState = .importingFITSessions
        session.phase = .importing
        session.progress = WorkoutBatchImportProgress(
            phase: .importing,
            totalCount: session.selectedIDs.count
        )

        let selection = session.makeSelection()
        let fileURL = session.fileURL
        let existing = host?.workouts ?? []
        let completedName = session.fileName
        let elevationCorrection = self.elevationCorrection.demImportCorrection
        session.correctsElevation = elevationCorrection != nil

        fitImportTask?.cancel()
        fitImportTask = Task(name: "importFITSessions") { [weak self] in
            guard let self else { return }
            do {
                let report = try await Signposts.batchImport(itemCount: selection.selectedCandidateIDs.count) {
                    try await fitSessionService.importSessions(
                        selection,
                        from: fileURL,
                        existingWorkouts: existing,
                        storeActor: storeActor,
                        elevationCorrection: elevationCorrection
                    ) { progress in
                        await MainActor.run {
                            self.fitSessionImportSession?.progress = progress
                        }
                    }
                }

                await self.finishBatchSheetImport(
                    wasCancelled: report.wasCancelled,
                    commitFailed: report.commitFailed,
                    importedCount: report.importedCount,
                    errorMessage: report.errorMessage,
                    completedName: completedName,
                    commitFailedFallback: studioLocalized("Could not save the imported sessions."),
                    storeActor: storeActor,
                    applyReport: { message in
                        session.report = report
                        session.phase = .report
                        if let message { session.errorMessage = message }
                    },
                    onLoadFailure: { message in session.errorMessage = message }
                )
                if session.isWatchFolderReview,
                   let outcome = Self.watchFolderReviewOutcome(of: report) {
                    self.watchFolderCoordinator?.resolvePendingReview(fileURL: fileURL, outcome: outcome)
                }
            } catch is CancellationError {
                // Cancelled before the service could return its own report.
                self.finishBatchSheetTaskCancellation(applyReport: {
                    session.report = FITSessionBatchImportReport(wasCancelled: true)
                    session.phase = .report
                })
            } catch {
                self.finishBatchSheetTaskError(
                    message: error.localizedDescription,
                    applyReport: {
                        session.report = FITSessionBatchImportReport(
                            commitFailed: true,
                            errorMessage: error.localizedDescription
                        )
                        session.phase = .report
                        session.errorMessage = error.localizedDescription
                    }
                )
            }
        }
    }

    /// When a watch folder's queued review is done, and how the watch folder
    /// records it. The review is done once its import saves a session,
    /// whether every session or only the ones the user chose, and when every
    /// selected session was already in the library, which the watch folder
    /// records as a duplicate. It returns `nil` when nothing was saved for
    /// another reason: a cancelled import (the batch rolls back), a failed
    /// commit, or selected sessions that could not be imported. The file then
    /// stays queued and the banner offers it again, as after a cancelled
    /// review, so a staging failure that is fixed later can be retried.
    static func watchFolderReviewOutcome(of report: FITSessionBatchImportReport) -> WatchFolderImportOutcome? {
        if report.importedCount > 0 {
            return .imported
        }
        guard !report.commitFailed, !report.wasCancelled, !report.items.isEmpty,
              report.items.allSatisfy({ $0.status == .duplicate })
        else {
            return nil
        }
        return .skippedDuplicate
    }

    /// Cancel an in-progress FIT session import, or dismiss the review sheet.
    ///
    /// During `.importing`, only requests cooperative cancellation and keeps
    /// the sheet until the task returns a cancelled (or committed) report so
    /// the user always sees a structured outcome; that report stays until the
    /// user dismisses it. Announcement happens once on task completion, not
    /// here.
    func cancelFITSessionImport() {
        cancelBatchSheet(
            task: &fitImportTask,
            phase: fitSessionImportSession.map {
                switch $0.phase {
                case .reviewing: return .reviewing
                case .importing: return .importing
                case .report: return .report
                }
            },
            dismissSession: { fitSessionImportSession = nil }
        )
    }

    /// Dismiss the FIT sheet after a completed report.
    func dismissFITSessionImport() {
        fitSessionImportSession = nil
        host?.operationState = .idle
    }

    /// Open the newest imported session from the FIT report.
    func viewMostRecentFITImportedRun() {
        guard let report = fitSessionImportSession?.report,
              let id = report.selectedWorkoutID,
              host?.workout(id: id) != nil
        else {
            dismissFITSessionImport()
            return
        }
        dismissFITSessionImport()
        host?.openWorkout(id: id, persistSelection: true, then: nil)
    }

    /// Open All Runs after a FIT session import.
    func showAllRunsAfterFITImport() {
        dismissFITSessionImport()
        host?.showWorkoutLibrary(restoreManualQuery: true)
    }

    // MARK: - Shared batch-sheet lifecycle

    /// UI phases shared by the Strava archive, multi-session FIT, and Apple
    /// Health review sheets.
    enum BatchSheetPhase {
        case reviewing
        case importing
        case report
    }

    /// Shared cancel semantics for the batch review sheets.
    ///
    /// During `.importing`, only requests cooperative cancellation and keeps
    /// the sheet: the task then ends in a report (cancelled, or committed when
    /// the commit won the race) that stays until the user dismisses it.
    /// Announcement for that path happens on task completion. Review-phase
    /// cancel dismisses immediately, because nothing has been staged yet and
    /// there is no outcome to report.
    func cancelBatchSheet(
        task: inout Task<Void, Never>?,
        phase: BatchSheetPhase?,
        dismissSession: () -> Void
    ) {
        task?.cancel()
        task = nil
        switch phase {
        case .importing:
            break
        case .report:
            break
        case .reviewing, nil:
            dismissSession()
            host?.operationState = .idle
            announcementPolicy.handle(.importCancelled)
        }
    }

    /// Shared post-import sheet finish path for the batch sheets.
    ///
    /// Every outcome ends on a report the user dismisses, a cancelled pass
    /// included. The batch seam rolls back everything a cancelled pass staged,
    /// so its report says nothing was saved; closing the sheet instead would
    /// leave the user to guess whether the import finished.
    func finishBatchSheetImport(
        wasCancelled: Bool,
        commitFailed: Bool,
        importedCount: Int,
        errorMessage: String?,
        completedName: String,
        commitFailedFallback: String,
        storeActor: WorkoutLibraryStoreActor,
        applyReport: (_ errorMessage: String?) -> Void,
        onLoadFailure: (String) -> Void
    ) async {
        // A cancel that raced a successful commit falls through: the library
        // changed, so it is reported as the import it was.
        if wasCancelled, importedCount == 0, !commitFailed {
            applyReport(nil)
            host?.operationState = .idle
            announcementPolicy.handle(.importCancelled)
            return
        }

        if commitFailed {
            host?.operationState = .idle
            let message = errorMessage ?? commitFailedFallback
            applyReport(message)
            announcementPolicy.handle(.importFailed(message: message))
            return
        }

        if importedCount > 0 {
            await host?.reloadLibraryAfterBatchCommit(onLoadFailure: onLoadFailure)
        }

        applyReport(nil)
        host?.operationState = .idle
        if importedCount > 0 {
            announcementPolicy.handle(.importCompleted(name: completedName))
        }
    }

    /// A cancel that reached the caller as a thrown `CancellationError`, before
    /// the service could return a report of its own, ends the same way: a
    /// cancelled report on the open sheet.
    func finishBatchSheetTaskCancellation(applyReport: () -> Void) {
        host?.operationState = .idle
        applyReport()
        announcementPolicy.handle(.importCancelled)
    }

    func finishBatchSheetTaskError(
        message: String,
        applyReport: () -> Void
    ) {
        host?.operationState = .idle
        applyReport()
        announcementPolicy.handle(.importFailed(message: message))
    }
}
