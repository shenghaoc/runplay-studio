import Foundation
import Testing
import Synchronization
@testable import RunPlayStudio
@testable import RunPlayCore

#if DEBUG
// The synthetic map preparer injected throughout this suite is compiled
// only in DEBUG builds; guard the file so release-mode test builds — used
// by every benchmark script — still compile.
@Suite struct WorkoutVideoExportViewModelTests {
    @Test func testInitialConfigurationAndFilename() {
        let workout = sampleWorkout()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .dark,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: SyntheticWorkoutVideoMapPreparer()),
            announcementPolicy: .silent()
        )
        #expect(vm.configuration.duration == .thirtySeconds)
        #expect(vm.configuration.appearance == .dark)
        #expect(vm.defaultFilename().hasSuffix("-replay.mp4"))
    }

    @Test func testDurationChangeDoesNotDropCachedMapAfterPrepare() async throws {
        let exporter = WorkoutVideoExporter(mapPreparer: CountingVideoMapPreparer())
        let counting = exporter // preparer is inside
        _ = counting

        let preparer = CountingVideoMapPreparer()
        let smallPolicy = WorkoutVideoExportPolicy(
            width: 320,
            height: 180,
            framesPerSecond: 10,
            averageBitRate: 400_000,
            maximumFrameCount: 900
        )
        let posterPolicy = WorkoutVideoExportPolicy(
            width: 160,
            height: 90,
            framesPerSecond: 10,
            averageBitRate: 200_000,
            maximumFrameCount: 900
        )
        let vm = WorkoutVideoExportViewModel(
            workout: sampleWorkout(),
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: smallPolicy,
            posterPolicy: posterPolicy
        )

        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.posterImage != nil || vm.mapFailureMessage != nil }
        #expect(vm.posterImage != nil, "Poster should be ready before duration change")
        let preparesAfterFirst = preparer.prepareCount
        #expect(preparesAfterFirst >= 1)

        // Assign whole configuration so Observable didSet fires reliably.
        var updated = vm.configuration
        updated.duration = .fifteenSeconds
        vm.configuration = updated
        try await waitUntil(timeout: 5) { !vm.isPreparingPoster }
        #expect(preparer.prepareCount == preparesAfterFirst)
        #expect(vm.posterImage != nil)
    }

    @Test func testDurationChangeReusesMapPreparationAlreadyInFlight() async throws {
        let preparer = GatedCountingVideoMapPreparer()
        let workout = sampleWorkout()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            analysisContext: WorkoutAnalysisContext(workout: workout),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 600
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 600
            )
        )

        vm.onAppear()
        await preparer.waitUntilStarted()
        #expect(preparer.prepareCount == 1)

        var updated = vm.configuration
        updated.duration = .fifteenSeconds
        vm.configuration = updated
        try await Task.sleep(for: .milliseconds(50))
        #expect(preparer.prepareCount == 1)

        await preparer.release()
        try await waitUntil(timeout: 5) { vm.canExport }
        #expect(preparer.prepareCount == 1)
        #expect(vm.configuration.duration == .fifteenSeconds)
    }

    @Test func testAppearanceChangeRequestsNewMap() async throws {
        let preparer = CountingVideoMapPreparer()
        let vm = WorkoutVideoExportViewModel(
            workout: sampleWorkout(),
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            )
        )
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.posterImage != nil || vm.phase == .failed }
        let first = preparer.prepareCount
        var updated = vm.configuration
        updated.appearance = .dark
        vm.configuration = updated
        try await waitUntil(timeout: 5) {
            preparer.prepareCount > first || vm.mapFailureMessage != nil
        }
        #expect(preparer.prepareCount > first)
    }

    @Test func testExportWithTheRealExporterWritesATemporaryFileUntilItIsSaved() async throws {
        let workout = sampleWorkout()
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            )
        )
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.posterImage != nil }

        await vm.export()

        let encoded = try #require(vm.encodedVideoURL)
        #expect(vm.phase == .awaitingDestination)
        #expect(!vm.isExporting)
        #expect(vm.lastExportedFilename == nil)
        #expect(try Data(contentsOf: encoded).isEmpty == false)

        vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Chosen.mp4")))
        #expect(vm.phase == .completed)
        #expect(vm.lastExportedFilename == "Chosen.mp4")
        #expect(vm.encodedVideoURL == nil)
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
    }

    @Test func testExportFailureCanRetryAndCompletionProgressCannotRaceFilename() async throws {
        let attempts = AttemptCounter()
        let recorder = RecordingAccessibilityAnnouncer()
        let client = TestVideoExportClient { url, progress in
            let attempt = await attempts.next()
            if attempt == 1 {
                throw WorkoutVideoExportError.finalizationFailed(
                    "/private/tmp/runplay-video-secret.mp4"
                )
            }
            // A client that reports completion before returning must not make
            // the sheet observe completion before the result filename exists.
            await progress(WorkoutVideoExportProgress(
                phase: .completed,
                completedFrames: 150,
                totalFrames: 150
            ))
            return Self.fakeResult(url: url)
        }
        let vm = makeViewModel(
            workout: sampleWorkout(),
            exporter: client,
            announcementPolicy: AccessibilityAnnouncementPolicy(announcer: recorder)
        )
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.canExport }

        await vm.export()
        #expect(vm.phase == .failed)
        #expect(vm.encodedVideoURL == nil, "a failed encode never asks where to save")
        #expect(vm.canExport)
        #expect(!(vm.errorMessage?.contains("/private/tmp") ?? true))

        await vm.export()
        #expect(vm.phase == .awaitingDestination)
        #expect(vm.lastExportedFilename == nil)
        #expect(!vm.canExport, "the encoded video is waiting to be saved")

        vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Retry.mp4")))
        #expect(vm.phase == .completed)
        #expect(vm.lastExportedFilename == "Retry.mp4")
        #expect(
            recorder.messages.filter { $0.hasPrefix("Video exported ") }.count == 1
        )
    }

    @Test func testCancellationStaysBusyUntilExporterCleanupAcknowledges() async throws {
        let gate = ExportCleanupGate()
        let folder = Mutex<URL?>(nil)
        let client = TestVideoExportClient { url, progress in
            folder.withLock { $0 = url.deletingLastPathComponent() }
            try Data("partial".utf8).write(to: url)
            await progress(WorkoutVideoExportProgress(
                phase: .encoding,
                completedFrames: 1,
                totalFrames: 150
            ))
            await gate.markStarted()
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                // Hold the task until deterministic cleanup is released.
            }
            await gate.waitForCleanupRelease()
            throw WorkoutVideoExportError.cancelled
        }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client)
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.canExport }

        let export = Task { await vm.export() }
        await gate.waitUntilStarted()
        vm.cancelExport()

        #expect(vm.isExporting)
        #expect(vm.isCancelling)
        #expect(!vm.canExport)
        #expect(vm.phase == .cancelling)

        await gate.releaseCleanup()
        await export.value
        #expect(!vm.isExporting)
        #expect(!vm.isCancelling)
        #expect(vm.phase == .cancelled)
        #expect(vm.encodedVideoURL == nil, "a cancelled encode never asks where to save")
        #expect(vm.canExport)
        let encodeFolder = try #require(folder.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: encodeFolder.path))
    }

    @Test func testFailedEncodeRemovesItsTemporaryFile() async throws {
        let folder = Mutex<URL?>(nil)
        let vm = makeViewModel(workout: sampleWorkout(), exporter: TestVideoExportClient { url, _ in
            folder.withLock { $0 = url.deletingLastPathComponent() }
            try Data("partial".utf8).write(to: url)
            throw WorkoutVideoExportError.finalizationFailed("disk full")
        })
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.canExport }

        await vm.export()

        #expect(vm.phase == .failed)
        #expect(vm.encodedVideoURL == nil)
        let encodeFolder = try #require(folder.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: encodeFolder.path))
    }

    /// How the save panel, or the sheet, ends after a finished encode.
    enum UnsavedOutcome: CaseIterable {
        case saveFailed, panelCancelled, sheetClosed
    }

    @Test(arguments: UnsavedOutcome.allCases)
    func testUnsavedVideoIsRemoved(outcome: UnsavedOutcome) async throws {
        let vm = makeViewModel(workout: sampleWorkout(), exporter: TestVideoExportClient { url, _ in
            try Data("video".utf8).write(to: url)
            return Self.fakeResult(url: url)
        })
        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.canExport }
        await vm.export()
        let encoded = try #require(vm.encodedVideoURL)
        #expect(FileManager.default.fileExists(atPath: encoded.path))

        switch outcome {
        case .saveFailed: vm.finishSaving(.failure(CocoaError(.fileWriteOutOfSpace)))
        case .panelCancelled: vm.cancelSaving()
        case .sheetClosed: vm.dismissCleanup()
        }

        #expect(vm.encodedVideoURL == nil)
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
        #expect(vm.lastExportedFilename == nil)
        #expect(vm.phase == .awaitingDestination)
        #expect((vm.errorMessage != nil) == (outcome == .saveFailed))
        #expect(vm.canExport, "the export can be tried again")
    }

    @Test func testUnavailableInitialRouteColorNormalizesToSolidTruthfully() async throws {
        let sparse = sampleWorkout(includeHeartRate: false)
        let vm = WorkoutVideoExportViewModel(
            workout: sparse,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .heartRate
            ),
            analysisContext: WorkoutAnalysisContext(workout: sparse),
            exporter: TestVideoExportClient.succeeding,
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await vm.updateAvailabilityProbe()
        try await waitUntil(timeout: 5) { !vm.isPreparingPoster }

        #expect(vm.configuration.routeColorMode == .solid)
        #expect(vm.posterAccessibilityLabel.contains("Solid route color"))
        #expect(!vm.isModeAvailable(.heartRate))
    }

    @Test func testPosterFailureCanRetry() async throws {
        let client = TestVideoExportClient(posterFailuresBeforeSuccess: 1) { url, _ in
            Self.fakeResult(url: url)
        }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client)

        vm.onAppear()
        try await waitUntil(timeout: 5) { vm.canRetryPreview }

        #expect(vm.phase == .failed)
        #expect(vm.posterImage == nil)
        #expect(!vm.canExport)

        vm.retryPreview()
        try await waitUntil(timeout: 5) { vm.canExport }

        #expect(vm.phase == .awaitingDestination)
        #expect(vm.posterImage != nil)
        #expect(vm.errorMessage == nil)
        #expect(!vm.isPreviewFailure)
    }

    // MARK: - Helpers

    private func sampleWorkout(includeHeartRate: Bool = true) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<25 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 4),
                    latitude: 37.77 + index * 0.0001,
                    longitude: -122.42 + index * 0.00008,
                    altitudeMeters: 12 + index,
                    distanceFromStartMeters: index * 12,
                    elapsedSeconds: index * 4,
                    paceSecondsPerKilometer: 300,
                    heartRateBPM: includeHeartRate ? 138 : nil
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "VM Video", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 288, totalElapsedSeconds: 96)
        )
    }

    private func waitUntil(timeout: TimeInterval, predicate: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        Issue.record("Timed out waiting for condition")
    }

    private func makeViewModel(
        workout: RunWorkout,
        exporter: any WorkoutVideoExportClient,
        announcementPolicy: AccessibilityAnnouncementPolicy = .silent()
    ) -> WorkoutVideoExportViewModel {
        WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            analysisContext: WorkoutAnalysisContext(workout: workout),
            exporter: exporter,
            announcementPolicy: announcementPolicy,
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            )
        )
    }

    nonisolated private static func fakeResult(url: URL) -> WorkoutVideoExportResult {
        WorkoutVideoExportResult(
            url: url,
            filename: url.lastPathComponent,
            fileSizeBytes: 1,
            outputDurationSeconds: 15,
            frameCount: 150,
            width: 320,
            height: 180,
            framesPerSecond: 10
        )
    }
}

/// Counts MapKit/map preparation calls for duration-vs-appearance tests.
private nonisolated final class CountingVideoMapPreparer: WorkoutVideoMapPreparing, Sendable {
    private let countBox = Mutex(0)
    private let base = SyntheticWorkoutVideoMapPreparer()

    var prepareCount: Int {
        countBox.withLock { $0 }
    }

    func prepare(
        request: WorkoutVideoMapPreparationRequest
    ) async throws -> WorkoutVideoMapPreparation {
        countBox.withLock { $0 += 1 }
        return try await base.prepare(request: request)
    }
}

private nonisolated final class GatedCountingVideoMapPreparer: WorkoutVideoMapPreparing, Sendable {
    private let countBox = Mutex(0)
    private let gate = MapPreparationGate()
    private let base = SyntheticWorkoutVideoMapPreparer()

    var prepareCount: Int {
        countBox.withLock { $0 }
    }

    func prepare(
        request: WorkoutVideoMapPreparationRequest
    ) async throws -> WorkoutVideoMapPreparation {
        countBox.withLock { $0 += 1 }
        await gate.markStarted()
        await gate.waitForRelease()
        try Task.checkCancellation()
        return try await base.prepare(request: request)
    }

    func waitUntilStarted() async {
        await gate.waitUntilStarted()
    }

    func release() async {
        await gate.release()
    }
}

private actor MapPreparationGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func waitForRelease() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private nonisolated struct TestVideoExportClient: WorkoutVideoExportClient, Sendable {
    typealias ExportOperation = @Sendable (
        URL,
        @Sendable @concurrent (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult

    private let base = WorkoutVideoExporter(
        mapPreparer: SyntheticWorkoutVideoMapPreparer()
    )
    private let posterFailureCounter: PosterFailureCounter
    private let operation: ExportOperation

    init(
        posterFailuresBeforeSuccess: Int = 0,
        operation: @escaping ExportOperation
    ) {
        self.posterFailureCounter = PosterFailureCounter(
            failuresRemaining: posterFailuresBeforeSuccess
        )
        self.operation = operation
    }

    static let succeeding = TestVideoExportClient { url, _ in
        WorkoutVideoExportResult(
            url: url,
            filename: url.lastPathComponent,
            fileSizeBytes: 1,
            outputDurationSeconds: 15,
            frameCount: 150,
            width: 320,
            height: 180,
            framesPerSecond: 10
        )
    }

    func prepareMap(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?,
        profileProbe: RouteMetricProfileProbe?
    ) async throws -> WorkoutVideoMapPreparation {
        try await base.prepareMap(
            workout: workout,
            configuration: configuration,
            policy: policy,
            analysisContext: analysisContext,
            profileProbe: profileProbe
        )
    }

    func renderPosterResult(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        mapPreparation: WorkoutVideoMapPreparation,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?
    ) throws -> WorkoutVideoPoster {
        if posterFailureCounter.consumeFailure() {
            throw WorkoutVideoExportError.frameRenderingFailed("Poster test failure")
        }
        return try base.renderPosterResult(
            workout: workout,
            configuration: configuration,
            mapPreparation: mapPreparation,
            policy: policy,
            analysisContext: analysisContext
        )
    }

    func export(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        destinationURL: URL,
        policy: WorkoutVideoExportPolicy,
        mapPreparation: WorkoutVideoMapPreparation?,
        analysisContext: WorkoutAnalysisContext?,
        progress: @Sendable @concurrent (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult {
        try await operation(destinationURL, progress)
    }
}

private nonisolated final class PosterFailureCounter: Sendable {
    private let state: Mutex<Int>

    init(failuresRemaining: Int) {
        state = Mutex(failuresRemaining)
    }

    func consumeFailure() -> Bool {
        state.withLock { remaining in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }
}

private actor AttemptCounter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

private actor ExportCleanupGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var cleanupWaiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func waitForCleanupRelease() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            cleanupWaiters.append(continuation)
        }
    }

    func releaseCleanup() {
        released = true
        cleanupWaiters.forEach { $0.resume() }
        cleanupWaiters.removeAll()
    }
}
#endif
