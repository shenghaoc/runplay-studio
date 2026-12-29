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
/// an Apple Health export, or a Garmin Connect list. The import screen shows it.
@Observable
final class BatchImportSession {
    /// What the scan found.
    enum Source {
        case strava(WorkoutArchiveScanResult)
        case fit(FITSessionScanResult)
        case appleHealth(AppleHealthArchiveScanResult)
        case garminConnect(GarminConnectScanResult)
    }

    enum Phase {
        case reviewing
        case importing
        case report
    }

    static let garminName = "Garmin Connect" // l10n-exempt: product name

    /// The file with the runs. Nil for Garmin Connect.
    let fileURL: URL?
    let source: Source
    let counts: WorkoutBatchScanCounts
    var phase = Phase.reviewing
    var progress = WorkoutBatchImportProgress()
    var report: WorkoutBatchImportReport?
    /// Whether this import corrects elevation, so the report can say so.
    var correctsElevation = false

    init(fileURL: URL?, source: Source) {
        self.fileURL = fileURL
        self.source = source
        switch source {
        case .strava(let scan): counts = scan.counts
        case .fit(let scan): counts = scan.counts
        case .appleHealth(let scan): counts = scan.counts
        case .garminConnect(let scan): counts = scan.counts
        }
    }

    var fileName: String { fileURL?.lastPathComponent ?? Self.garminName }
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
        guard host?.operationState == .idle, !isPresentingImportSession else { return }
        let hasService = switch archive {
        case .strava: archiveService != nil
        case .appleHealth: appleHealthArchiveService != nil
        }
        guard storeActor != nil, hasService else {
            reportImportFailure(studioLocalized("Archive import is unavailable in this session."))
            return
        }

        startScan(named: url.lastPathComponent) { [weak self] in
            guard let source = try await self?.scanArchive(at: url, as: archive) else { throw UnknownArchive() }
            return BatchImportSession(fileURL: url, source: source)
        }
    }

    private struct UnknownArchive: LocalizedError {
        var errorDescription: String? {
            studioLocalized("This ZIP does not appear to be a supported Strava bulk export.")
        }
    }

    /// Scan a source while the import screen shows its name, then open the
    /// session or report the failure.
    func startScan(named name: String, makeSession: @escaping () async throws -> BatchImportSession) {
        let scan = BatchImportScan(filename: name)
        batchScan = scan
        host?.operationState = .scanning(filename: scan.filename)
        batchTask = Task(name: "scanArchive") { [weak self] in
            do {
                let session = try await makeSession()
                // A cancelled scan can finish after a replacement starts. It
                // may never change the new state.
                guard !Task.isCancelled, let self, batchScan?.id == scan.id else { return }
                batchSession = session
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
        /// The file has several runs, and the caller wants no screen.
        case needed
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
    func presentFITSessionReview(from url: URL, opensScreen: Bool = true) async -> FITSessionReviewPresentation {
        guard let fitSessionService else { return .notNeeded }

        host?.operationState = .scanning(filename: url.lastPathComponent)
        defer { host?.operationState = .idle }
        do {
            let result = try await fitSessionService.scanFITFile(at: url, existingWorkouts: storedWorkouts)
            try Task.checkCancellation()
            guard result.routing == .review else { return .notNeeded }
            guard opensScreen else { return .needed }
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
            if let event = Self.announcement(of: report, name: session.fileName) { announcementPolicy.handle(event) }
        }
    }

    /// What VoiceOver says about a finished import. A cancelled import is no
    /// failure, even when the source ended it first.
    static func announcement(of report: WorkoutBatchImportReport, name: String) -> AccessibilityAnnouncementEvent? {
        if report.importedCount > 0 { return .importCompleted(name: name) }
        if report.wasCancelled { return .importCancelled }
        guard report.commitFailed || report.stopReason != nil else { return nil }
        return .importFailed(
            message: report.errorMessage ?? report.stopReason ?? studioLocalized("Could not save imported workouts.")
        )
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
            guard let archiveService, let fileURL = session.fileURL else { throw CancellationError() }
            session.correctsElevation = elevationCorrection != nil
            return try await archiveService.importNewRuns(
                of: scan, from: fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, elevationCorrection: elevationCorrection, progress: progress
            )
        case .fit(let scan):
            guard let fitSessionService, let fileURL = session.fileURL else { throw CancellationError() }
            session.correctsElevation = elevationCorrection != nil
            return try await fitSessionService.importNewRuns(
                of: scan, from: fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, elevationCorrection: elevationCorrection, progress: progress
            )
        case .appleHealth(let scan):
            guard let appleHealthArchiveService, let fileURL = session.fileURL else { throw CancellationError() }
            return try await AppleHealthImportService(archiveService: appleHealthArchiveService).importNewRuns(
                of: scan, archiveAt: fileURL, existingWorkouts: existingWorkouts,
                storeActor: storeActor, progress: progress
            )
        case .garminConnect(let scan):
            guard let garminService else { throw CancellationError() }
            session.correctsElevation = elevationCorrection != nil
            return try await garminService.importNewRuns(
                of: scan, existingWorkouts: existingWorkouts,
                storeActor: storeActor, elevationCorrection: elevationCorrection, progress: progress
            )
        }
    }

    // MARK: - Cancel and close

    /// Cancel a scan or a running import, or close the review.
    ///
    /// A running import is only asked to stop: the screen stays and ends on a
    /// report, which says that nothing was saved, or that the commit came
    /// first. The Garmin setup stays open while its key is being removed.
    func cancelBatchImport() {
        if garminSetup != nil {
            if !isRemovingGarminKey { garminSetup = nil }
            return
        }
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
