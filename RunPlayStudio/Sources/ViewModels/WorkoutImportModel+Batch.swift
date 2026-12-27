import Foundation
import Observation
import RunPlayCore

/// A scan of an archive that is still running, even if two scans read the
/// same file.
struct BatchImportScan {
    let id = UUID()
    let filename: String
}

/// The archives the app imports runs from.
enum BatchImportArchive {
    case strava
    case appleHealth
}

/// One import of several runs: a Strava archive, a FIT file with several runs,
/// or an Apple Health export. The import screen shows it.
@Observable
final class BatchImportSession {
    /// What the scan found.
    enum Source {
        case strava(WorkoutArchiveScanResult)
        case fit(FITSessionScanResult)
        case appleHealth(AppleHealthArchiveScanResult)
    }

    enum Phase {
        case reviewing
        case importing
        case report
    }

    let fileURL: URL
    let source: Source
    let counts: WorkoutBatchScanCounts
    var phase = Phase.reviewing
    var progress = WorkoutBatchImportProgress()
    var report: WorkoutBatchImportReport?
    /// Whether this import corrects elevation, so the report can say so.
    var correctsElevation = false

    init(fileURL: URL, source: Source) {
        self.fileURL = fileURL
        self.source = source
        switch source {
        case .strava(let scan): counts = scan.counts
        case .fit(let scan): counts = scan.counts
        case .appleHealth(let scan): counts = scan.counts
        }
    }

    var fileName: String { fileURL.lastPathComponent }
}

// Import of several runs at once. The scan, the import and the report are the
// same for every source; the library changes only in one commit at the end.
extension WorkoutImportModel {

    // MARK: - Scan

    /// Scan a Strava bulk export or an Apple Health export. A cancelled scan
    /// only ends; a failed scan is reported.
    func beginArchiveImport(from url: URL, as archive: BatchImportArchive) {
        // One import at a time: two reviews would let a user commit one while
        // cancelling the other.
        guard host?.operationState == .idle, batchScan == nil, batchSession == nil else { return }
        let hasService = switch archive {
        case .strava: archiveService != nil
        case .appleHealth: appleHealthArchiveService != nil
        }
        guard storeActor != nil, hasService else {
            reportImportFailure(studioLocalized("Archive import is unavailable in this session."))
            return
        }

        let scan = BatchImportScan(filename: url.lastPathComponent)
        batchScan = scan
        host?.operationState = .scanning(filename: scan.filename)
        batchTask = Task(name: "scanArchive") { [weak self] in
            do {
                let source = try await self?.scanArchive(at: url, as: archive)
                // A cancelled scan can finish after a replacement starts. It
                // may never change the new state.
                guard !Task.isCancelled, let self, batchScan?.id == scan.id else { return }
                if let source {
                    batchSession = BatchImportSession(fileURL: url, source: source)
                } else {
                    reportImportFailure(
                        studioLocalized("This ZIP does not appear to be a supported Strava bulk export.")
                    )
                }
            } catch {
                guard !Task.isCancelled, let self, batchScan?.id == scan.id else { return }
                reportImportFailure(error.localizedDescription)
            }
            guard let self, batchScan?.id == scan.id else { return }
            batchScan = nil
            host?.operationState = .idle
        }
    }

    /// The scan of one archive, or nil for a ZIP that is no Strava export.
    private func scanArchive(at url: URL, as archive: BatchImportArchive) async throws -> BatchImportSession.Source? {
        switch archive {
        case .strava:
            guard let result = try await archiveService?.scanArchive(at: url, existingWorkouts: storedWorkouts),
                  result.isRecognizedStravaExport
            else { return nil }
            return .strava(result)
        case .appleHealth:
            guard let result = try await appleHealthArchiveService?.scan(
                archiveAt: url,
                existingLibraryRuns: AppleHealthLibraryRunWindow.windows(for: storedWorkouts),
                isCancelled: { Task.isCancelled }
            ) else { return nil }
            return .appleHealth(result)
        }
    }

    /// Why the import screen did or did not open for a FIT file.
    enum FITSessionReviewPresentation {
        /// The screen opened.
        case presented
        case cancelled
        /// The scan refused the file (it cannot be read, is too large, or
        /// has too many sessions).
        case rejected(String)
        /// The file has at most one run with GPS and takes the direct path.
        case notNeeded
        /// The file could not be read as FIT.
        case unreadable
    }

    /// Scan a FIT file and, when it holds several runs, open the import
    /// screen. The caller reports any other result.
    func presentFITSessionReview(from url: URL) async -> FITSessionReviewPresentation {
        guard let fitSessionService else { return .notNeeded }

        host?.operationState = .scanning(filename: url.lastPathComponent)
        defer { host?.operationState = .idle }
        do {
            let result = try await fitSessionService.scanFITFile(at: url, existingWorkouts: storedWorkouts)
            try Task.checkCancellation()
            guard result.routing == .review else { return .notNeeded }
            batchSession = BatchImportSession(fileURL: url, source: .fit(result))
            return .presented
        } catch is CancellationError {
            return .cancelled
        } catch let error as FITSessionImportError {
            return .rejected(error.localizedDescription)
        } catch {
            // The single-file importer reports a file it cannot parse.
            return .unreadable
        }
    }

    // MARK: - Import

    /// Import the new runs of the open session.
    func confirmBatchImport() {
        guard let session = batchSession, let storeActor,
              session.phase == .reviewing, session.counts.newCount > 0
        else { return }

        host?.operationState = .importingBatch
        session.phase = .importing
        session.progress = WorkoutBatchImportProgress(totalCount: session.counts.newCount)
        let existing = storedWorkouts
        let elevationCorrection = elevationCorrection.demImportCorrection

        batchTask?.cancel()
        batchTask = Task(name: "importBatch") { [weak self] in
            guard let self else { return }
            var report: WorkoutBatchImportReport
            do {
                report = try await importNewRuns(
                    of: session, existingWorkouts: existing, storeActor: storeActor,
                    elevationCorrection: elevationCorrection
                )
            } catch is CancellationError {
                report = WorkoutBatchImportReport()
                report.wasCancelled = true
            } catch {
                report = WorkoutBatchImportReport()
                report.commitFailed = true
                report.errorMessage = error.localizedDescription
            }
            if report.importedCount > 0 {
                await host?.reloadLibraryAfterBatchCommit { report.errorMessage = $0 }
            }
            // Every result ends on a report that the user closes. A cancelled
            // import says that nothing was saved.
            session.report = report
            session.phase = .report
            host?.operationState = .idle
            if report.importedCount > 0 {
                announcementPolicy.handle(.importCompleted(name: session.fileName))
            } else if report.commitFailed {
                announcementPolicy.handle(.importFailed(
                    message: report.errorMessage ?? studioLocalized("Could not save imported workouts.")
                ))
            } else if report.wasCancelled {
                announcementPolicy.handle(.importCancelled)
            }
        }
    }

    private func importNewRuns(
        of session: BatchImportSession,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection?
    ) async throws -> WorkoutBatchImportReport {
        let progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { [weak session] progress in
            await MainActor.run { session?.progress = progress }
        }
        switch session.source {
        case .strava(let scan):
            guard let archiveService else { throw CancellationError() }
            session.correctsElevation = elevationCorrection != nil
            return try await archiveService.importNewRuns(
                of: scan, from: session.fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, elevationCorrection: elevationCorrection, progress: progress
            )
        case .fit(let scan):
            guard let fitSessionService else { throw CancellationError() }
            session.correctsElevation = elevationCorrection != nil
            return try await fitSessionService.importNewRuns(
                of: scan, from: session.fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, elevationCorrection: elevationCorrection, progress: progress
            )
        case .appleHealth(let scan):
            guard let appleHealthArchiveService else { throw CancellationError() }
            return try await AppleHealthImportService(archiveService: appleHealthArchiveService).importNewRuns(
                of: scan, archiveAt: session.fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, progress: progress
            )
        }
    }

    // MARK: - Cancel and close

    /// Cancel a scan or a running import, or close the review.
    ///
    /// A running import is only asked to stop: the screen stays and ends on a
    /// report, which says that nothing was saved, or that the commit came
    /// first.
    func cancelBatchImport() {
        batchTask?.cancel()
        batchTask = nil
        if batchScan != nil {
            batchScan = nil
        } else if batchSession?.phase == .reviewing {
            batchSession = nil
        } else {
            return
        }
        host?.operationState = .idle
        announceImportCancelled()
    }

    /// Close the import screen after its report.
    func dismissBatchImport() {
        batchSession = nil
        host?.operationState = .idle
    }
}
