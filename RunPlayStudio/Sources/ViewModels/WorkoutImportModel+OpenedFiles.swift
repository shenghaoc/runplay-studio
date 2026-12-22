import Foundation
import Observation
import RunPlayCore

// Files that arrive from outside the app's own import commands: Open With,
// the Dock icon, and drops on the window. All of them share one queue.
extension WorkoutImportModel {

    /// Import files one after another, in this order, after those already
    /// waiting.
    ///
    /// A file waits while the library is loading, another operation runs, or a
    /// sheet, alert or file panel is open. Files that are waiting together end
    /// in one summary.
    func openFiles(_ urls: [URL]) {
        openedFiles.append(contentsOf: urls)
        guard openedFilesTask == nil, !openedFiles.isEmpty else { return }
        openedFilesTask = Task(name: "importOpenedFiles") { [weak self] in
            await self?.importOpenedFiles()
        }
    }

    private func importOpenedFiles() async {
        defer { openedFilesTask = nil }
        var summary = OpenedFilesSummary()
        /// The last file imported without a review; a review selects its own.
        var lastImported: RunWorkout?

        while true {
            guard await waitUntilFileCanBeImported() else { return }
            guard !openedFiles.isEmpty else { break }
            let url = openedFiles.removeFirst()
            isImportingOpenedFile = true
            defer { isImportingOpenedFile = false }
            let filename = url.lastPathComponent
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            guard Self.isSupported(url) else {
                summary.unsupported.append(filename)
                continue
            }
            let outcome = url.pathExtension.lowercased() == "zip"
                ? await openArchive(at: url)
                : await importFile(from: url, skipsDuplicates: true)
            switch outcome {
            case .imported(let workout):
                summary.imported.append(filename)
                lastImported = workout
            case .duplicate:
                summary.duplicates.append(filename)
            case .cancelled:
                summary.notImported.append(filename)
            case .failed(let message):
                summary.failures.append((filename, message))
            case .reviewing:
                let selectsReviewedRun = await finishReview(of: filename, summary: &summary)
                if selectsReviewedRun { lastImported = nil }
            }
        }
        if let lastImported {
            host?.selectWorkout(lastImported, persistSelection: false)
        }
        report(summary, lastImported: lastImported)
    }

    private static func isSupported(_ url: URL) -> Bool {
        let fileExtension = url.pathExtension.lowercased()
        return url.isFileURL
            && (fileExtension == "zip" || WorkoutImporterFactory.supportedExtensions.contains(fileExtension))
    }

    /// Returns false when the task was cancelled.
    private func waitUntilFileCanBeImported() async -> Bool {
        await Self.wait { [weak host] in host?.canImportOpenedFile ?? true } && host != nil
    }

    /// Wait until no opened file is being imported.
    ///
    /// The queue can resume as soon as a file panel closes. An import that was
    /// chosen in the panel waits here instead of being refused.
    func waitForOpenedFiles() async {
        guard isImportingOpenedFile else { return }
        _ = await Self.wait { [weak self] in
            guard let self else { return true }
            return !isImportingOpenedFile && host?.canImportOpenedFile ?? true
        }
    }

    /// Returns false when the task was cancelled.
    private static func wait(until condition: @escaping @MainActor @Sendable () -> Bool) async -> Bool {
        while !Task.isCancelled {
            if condition() { return true }
            for await isMet in Observations(condition) where isMet { break }
        }
        return false
    }

    // MARK: - Archives

    /// Open the review that the archive's contents call for.
    private func openArchive(at url: URL) async -> FileImportOutcome {
        isRoutingOpenedArchive = true
        openedArchiveFailure = nil
        defer { isRoutingOpenedArchive = false }

        host?.operationState = .scanningArchive(filename: url.lastPathComponent)
        let isHealthExport: Bool
        let isStravaExport: Bool
        do {
            isHealthExport = try await appleHealthScanner?.containsHealthExport(archiveAt: url) ?? false
            isStravaExport = isHealthExport
                ? false
                : try await archiveService?.containsActivityTable(archiveAt: url) ?? false
        } catch {
            host?.operationState = .idle
            return error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
        host?.operationState = .idle

        if isHealthExport {
            beginAppleHealthImport(from: url)
            await appleHealthTask?.value
        } else if isStravaExport {
            beginArchiveImport(from: url)
            await archiveTask?.value
        } else {
            return .failed(studioLocalized(
                "This ZIP holds neither an Apple Health export nor a Strava bulk export."
            ))
        }
        if let openedArchiveFailure { return .failed(openedArchiveFailure) }
        return isPresentingImportSession ? .reviewing : .cancelled
    }

    /// Wait until the user closes the open review, and record how it ended.
    /// Returns whether it added runs, the newest of which it selected.
    private func finishReview(of filename: String, summary: inout OpenedFilesSummary) async -> Bool {
        let archive = archiveSession
        let fitSessions = fitSessionImportSession
        let healthExport = appleHealthSession
        guard await waitUntilFileCanBeImported() else { return false }

        let importedCount = archive?.report?.importedCount
            ?? fitSessions?.report?.importedCount
            ?? healthExport?.report?.addedWorkoutCount
            ?? 0
        let hasReport = archive?.report != nil || fitSessions?.report != nil || healthExport?.report != nil
        let error = archive?.errorMessage ?? fitSessions?.errorMessage ?? healthExport?.errorMessage
        if importedCount > 0 {
            summary.imported.append(filename)
        } else if let error {
            summary.failures.append((filename, error))
        } else {
            summary.notImported.append(filename)
        }
        if hasReport { summary.shownReportCount += 1 }
        return importedCount > 0
    }

    // MARK: - Report

    /// One imported file is reported as the import command reports it. Several
    /// files, or one that was not imported, end in one alert and one
    /// announcement.
    private func report(_ summary: OpenedFilesSummary, lastImported: RunWorkout?) {
        if summary.fileCount == 1 {
            if let lastImported, let filename = summary.imported.first {
                announceImportCompleted(lastImported, filename: filename)
                return
            }
            // The review has already shown its own report.
            if summary.shownReportCount == 1 { return }
        }
        guard summary.fileCount > 0 else { return }
        host?.presentError(summary.message)
        announcementPolicy.handle(.openedFilesImported(
            summary: summary.spokenMessage,
            hasFailures: summary.hasFailures
        ))
    }
}
