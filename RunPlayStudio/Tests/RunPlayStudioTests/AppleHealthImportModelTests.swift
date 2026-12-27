import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The scan of an Apple Health export, driven through the import model.
@Suite final class AppleHealthImportModelTests {

    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleHealthImportModelTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    /// `beforeExtraction` runs in the scan, just before the document is read.
    private func makeAppState(beforeExtraction: @escaping @Sendable () -> Void = {}) -> AppState {
        AppState(
            storeActor: WorkoutLibraryStoreActor(
                store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))
            ),
            importService: WorkoutImportService(),
            appleHealthArchiveService: AppleHealthArchiveService(
                policy: .default,
                extractionRoot: tempDir.appendingPathComponent("extractions"),
                staleExtractionAge: 3_600,
                availableCapacity: { _ in
                    beforeExtraction()
                    return nil
                }
            ),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
    }

    private func exportArchive(_ document: String) throws -> URL {
        let url = tempDir.appendingPathComponent("export.zip")
        try StoredZip.build([(path: "apple_health_export/export.xml", data: Data(document.utf8))]).write(to: url)
        return url
    }

    private func healthDocument(runningFrom start: Int64, to end: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let stamps = [start, end].map { formatter.string(from: Date(timeIntervalSince1970: TimeInterval($0))) }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <HealthData locale="en_US">
        <Workout workoutActivityType="HKWorkoutActivityTypeRunning" startDate="\(stamps[0])" endDate="\(stamps[1])"/>
        </HealthData>
        """
    }

    @Test func testAFailedScanLeavesNothingOpenOnceItsAlertIsClosed() async throws {
        let appState = makeAppState()

        appState.imports.beginArchiveImport(from: try exportArchive("<NotHealthData/>"), as: .appleHealth)
        #expect(appState.isModalPresentationActive, "the scan has a screen")
        await appState.imports.batchTask?.value
        #expect(appState.showingError)

        appState.closeErrorAlert()
        #expect(!appState.isModalPresentationActive)
        #expect(appState.operationState == .idle)
    }

    @Test func testACancelledScanThatFinishesLateDoesNotChangeItsReplacement() async throws {
        let archive = try exportArchive(healthDocument(runningFrom: 0, to: 600))
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            release.signal()
        }
        let appState = makeAppState {
            entered.signal()
            _ = release.wait(timeout: .now() + 15)
        }
        appState.imports.beginArchiveImport(from: archive, as: .appleHealth)
        let cancelled = try #require(appState.imports.batchTask)
        let waitForEntered: @Sendable () -> Bool = { entered.wait(timeout: .now() + 10) == .success }
        try #require(await Task.detached { waitForEntered() }.value)

        appState.imports.cancelBatchImport()
        #expect(!appState.isModalPresentationActive)
        // The same file again, while the cancelled scan still holds the reader.
        // The second scan cannot finish without a second signal.
        appState.imports.beginArchiveImport(from: archive, as: .appleHealth)
        let replacement = try #require(appState.imports.batchTask)
        let replacementScan = try #require(appState.imports.batchScan)
        release.signal()
        await cancelled.value
        #expect(appState.imports.batchScan?.id == replacementScan.id)
        #expect(appState.operationState == .scanning(filename: "export.zip"))
        #expect(appState.imports.batchSession == nil)
        #expect(!appState.showingError)

        release.signal()
        await replacement.value
        #expect(appState.operationState == .idle)
        #expect(appState.imports.batchSession?.counts == WorkoutBatchScanCounts(newCount: 1))
    }

    /// Bundled demos stand in for an empty library without being in it.
    @Test func testBundledDemosDoNotCountAsLibraryRuns() async throws {
        let appState = makeAppState()
        appState.libraryLoader.loadSampleWorkouts()
        let demo = try #require(appState.workouts.first)
        let window = try #require(AppleHealthLibraryRunWindow(workout: demo))
        let archive = try exportArchive(healthDocument(runningFrom: window.startSeconds, to: window.endSeconds))

        appState.imports.beginArchiveImport(from: archive, as: .appleHealth)
        await appState.imports.batchTask?.value
        #expect(appState.imports.batchSession?.counts == WorkoutBatchScanCounts(newCount: 1))

        appState.imports.confirmBatchImport()
        await appState.imports.batchTask?.value
        #expect(appState.imports.batchSession?.report?.importedCount == 1)
    }
}
