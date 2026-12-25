import Foundation
import CoreGraphics
import Synchronization
@testable import RunPlayStudio
import RunPlayCore
import Testing
import CoreTransferable
import UniformTypeIdentifiers

@Suite(.timeLimit(.minutes(1))) struct PNGSummaryExportViewModelTests {
    @Test func testInitialConfigurationRespectsNoRoute() async {
        let workout = noGPSWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )
        #expect(!vm.hasUsableRoute)
        #expect(!vm.configuration.includeMap)
    }

    @Test func testMetricsOnlyPreviewSucceeds() async throws {
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .dark,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForReady(vm)
        #expect(vm.phase == .ready)
        #expect(vm.previewData != nil)
        #expect(vm.canExportCurrentPreview)
        let previewData = try #require(vm.previewData)
        let size = try #require(PNGExportRenderer.pngPixelSize(of: previewData))
        #expect(size.width == 1_200)
        #expect(size.height == 1_600)
    }

    /// `ShareLink` exports the item through the same Transferable call.
    @Test func testSharingExportsTheCardThatSavingWouldWrite() async throws {
        let vm = PNGSummaryExportViewModel(
            workout: sampleRouteWorkout(),
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForReady(vm)
        let saved = try #require(vm.previewData)
        let shared = vm.sharedCard

        #expect(shared.suggestedFilename == vm.defaultFilename())
        #expect(shared.exportedContentTypes() == [.png])
        #expect(try await shared.exported(as: .png) == saved)

        let received = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedCardTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: received) }
        let file = try await shared.export(to: received, contentType: .png)
        #expect(file.lastPathComponent == vm.defaultFilename())
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func testMapFailureExposesRetryAndExportWithoutMap() async {
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForPhase(vm) { $0.phase == .failed || $0.mapFailureMessage != nil }
        #expect(vm.mapFailureMessage != nil)

        vm.exportWithoutMap()
        await waitForReady(vm)
        #expect(!vm.configuration.includeMap)
        #expect(vm.phase == .ready)
        #expect(vm.previewData != nil)
    }

    @Test func testFailedRefreshCannotExportStaleReadyPreview() async {
        let vm = PNGSummaryExportViewModel(
            workout: sampleRouteWorkout(),
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )

        vm.onAppear()
        await waitForReady(vm)
        #expect(vm.canExportCurrentPreview)

        vm.configuration.includeMap = true
        await waitForPhase(vm) { $0.phase == .failed }

        #expect(vm.previewData != nil, "The prior preview remains visible while the error is explained")
        #expect(!vm.canExportCurrentPreview)
    }

    @Test func testSaveFailureKeepsCurrentPreviewAvailableForRetry() async {
        let vm = PNGSummaryExportViewModel(
            workout: sampleRouteWorkout(),
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: FailingMapSnapshotter(),
            announcementPolicy: .silent()
        )

        vm.onAppear()
        await waitForReady(vm)
        vm.reportSaveFailure("Disk is full")

        #expect(vm.phase == .ready)
        #expect(vm.errorMessage == "Disk is full")
        #expect(vm.canExportCurrentPreview)
    }

    @Test func testMetricPreviewReusesAvailabilityProbe() async {
        let recorder = ProfileProbeRecorder()
        let vm = PNGSummaryExportViewModel(
            workout: sampleRouteWorkout(),
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .pace
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            profileBuilder: ProbeRecordingProfileBuilder(recorder: recorder),
            announcementPolicy: .silent()
        )

        await vm.updateAvailabilityProbe()
        #expect(recorder.probeCount == 1)
        vm.onAppear()
        await waitForReady(vm)

        #expect(recorder.probeCount == 1)
        #expect(vm.canExportCurrentPreview)
    }

    @Test func testRetryAfterMapFailure() async {
        let counter = SnapshotCallCounter()
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: CountingFailThenSucceedSnapshotter(counter: counter),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForPhase(vm) { $0.mapFailureMessage != nil }
        #expect(counter.calls == 1)
        vm.retry()
        await waitForReady(vm)
        #expect(vm.phase == .ready)
        #expect(counter.calls >= 2)
    }

    @Test func testRapidConfigurationChangesOnlyLatestPublishes() async {
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForReady(vm)
        let lightPreview = vm.previewData
        vm.configuration.appearance = .dark
        vm.configuration.appearance = .light
        vm.configuration.appearance = .dark
        await waitForReady(vm)
        #expect(vm.phase == .ready)
        // The published preview is the one for the latest options: it is
        // marked ready for them, and it is not the light render.
        #expect(vm.canExportCurrentPreview)
        #expect(vm.previewData != nil)
        #expect(vm.previewData != lightPreview)
    }

    @Test func testCancellationDoesNotSurfaceAsError() async {
        let workout = sampleRouteWorkout()
        let snapshotter = SlowMapSnapshotter()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: snapshotter,
            announcementPolicy: .silent()
        )
        var started = snapshotter.started.makeAsyncIterator()
        vm.onAppear()
        let generation = vm.generateTask
        _ = await started.next()
        vm.cancel()
        await generation?.value
        #expect(vm.errorMessage == nil)
        #expect(vm.phase != .failed)
    }

    @Test func testCancelPropagatesIntoDetachedRoutePreparation() async {
        let recorder = CancellationProbeRecorder()
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .pace
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            profileBuilder: CancellationObservingProfileBuilder(recorder: recorder),
            announcementPolicy: .silent()
        )

        vm.onAppear()
        let generation = vm.generateTask
        await recorder.waitForStarted()
        vm.cancel()
        recorder.releaseProbe()
        await recorder.waitForObservedCancellation()
        await generation?.value
        #expect(vm.errorMessage == nil)
        #expect(vm.phase != .failed)
    }

    @Test func testAvailabilityProbeCancellationPropagatesIntoDetachedTask() async {
        let recorder = CancellationProbeRecorder()
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            profileBuilder: CancellationObservingProfileBuilder(recorder: recorder),
            announcementPolicy: .silent()
        )

        let probeTask = Task { await vm.updateAvailabilityProbe() }
        await recorder.waitForStarted()
        probeTask.cancel()
        recorder.releaseProbe()
        await probeTask.value
        await recorder.waitForObservedCancellation()
    }

    @Test func testNoPhaseArrivesAfterThePreviewIsReady() async {
        let announcer = AnnouncementHook()
        let vm = PNGSummaryExportViewModel(
            workout: sampleRouteWorkout(),
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            announcementPolicy: AccessibilityAnnouncementPolicy(announcer: announcer)
        )
        // The preview is announced right after its phase becomes `.ready`.
        var readyPhases: [PNGSummaryExportPhase] = []
        let phaseChanged = Mutex(false)
        announcer.onAnnounce = {
            withObservationTracking {
                readyPhases.append(vm.phase)
            } onChange: {
                phaseChanged.withLock { $0 = true }
            }
        }

        vm.onAppear()
        await vm.generateTask?.value

        #expect(readyPhases == [.ready])
        #expect(!phaseChanged.withLock { $0 })
        #expect(vm.phase == .ready)
    }

    @Test func testSaveReusesReadyPreview() async throws {
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await waitForReady(vm)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-png-export-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try await vm.save(to: url)
        let data = try Data(contentsOf: url)
        #expect(Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let size = try #require(PNGExportRenderer.pngPixelSize(of: data))
        #expect(size.width == 1_200)
        #expect(size.height == 1_600)
        #expect(vm.phase == .ready)
    }

    @Test func testPreviewAccessibilityLabelIncludesKeyOptions() async {
        let workout = sampleRouteWorkout()
        let vm = PNGSummaryExportViewModel(
            workout: workout,
            segments: [],
            initialConfiguration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .dark,
                routeColorMode: .pace
            ),
            mapSnapshotter: BlankMapSnapshotter(),
            announcementPolicy: .silent()
        )
        let label = vm.previewAccessibilityLabel()
        #expect(label.contains("Dark") || label.lowercased().contains("dark"))
        #expect(label.lowercased().contains("map") || label.lowercased().contains("pace"))
    }

    // MARK: - Helpers

    private func waitForReady(_ vm: PNGSummaryExportViewModel) async {
        await waitForPhase(vm) { $0.phase == .ready && $0.previewData != nil }
    }

    private func waitForPhase(
        _ vm: PNGSummaryExportViewModel,
        predicate: @escaping (PNGSummaryExportViewModel) -> Bool
    ) async {
        await vm.generateTask?.value
        #expect(
            predicate(vm),
            "unexpected view model phase (last=\(vm.phase), error=\(vm.errorMessage ?? "nil"), map=\(vm.mapFailureMessage ?? "nil"))"
        )
    }

    private func sampleRouteWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        points.reserveCapacity(40)
        for i in 0..<40 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 3),
                    latitude: 37.77 + index * 0.00015,
                    longitude: -122.42 + index * 0.00012,
                    altitudeMeters: 20 + index * 0.2,
                    distanceFromStartMeters: index * 12,
                    elapsedSeconds: index * 3,
                    heartRateBPM: 140 + Double(i % 10)
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "VM Test Run", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: 480,
                totalElapsedSeconds: 120,
                averagePaceSecondsPerKilometer: 250,
                elevationGainMeters: 8,
                averageHeartRateBPM: 145,
                maxHeartRateBPM: 160
            )
        )
    }

    private func noGPSWorkout() -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: "No GPS", activityType: "run"),
            source: .json,
            routePoints: [],
            summary: RunSummary(totalDistanceMeters: 0, totalElapsedSeconds: 0)
        )
    }
}

/// Runs a closure at each announcement.
private final class AnnouncementHook: AccessibilityAnnouncing {
    var onAnnounce: (() -> Void)?

    func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {
        onAnnounce?()
    }
}

// MARK: - Fake snapshotters

private nonisolated final class SnapshotCallCounter: Sendable {
    private let callsBox = Mutex(0)
    var calls: Int {
        callsBox.withLock { $0 }
    }
    func increment() {
        callsBox.withLock { $0 += 1 }
    }
}

private struct FailingMapSnapshotter: WorkoutMapSnapshotting {
    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        throw WorkoutMapSnapshotError.snapshotFailed("Simulated offline map failure")
    }
}

private struct BlankMapSnapshotter: WorkoutMapSnapshotting {
    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        let width = Int(request.size.width)
        let height = Int(request.size.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let basemap = context.makeImage()!
        let converter = LinearMapCoordinateConverter(routes: request.routes, size: request.size)
        return try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: request.routes,
            markers: request.markers,
            converter: converter,
            lineWidth: request.lineWidth
        )
    }
}

private struct CountingFailThenSucceedSnapshotter: WorkoutMapSnapshotting {
    let counter: SnapshotCallCounter
    private let success = BlankMapSnapshotter()

    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        counter.increment()
        if counter.calls == 1 {
            throw WorkoutMapSnapshotError.snapshotFailed("first failure")
        }
        return try await success.makeSnapshot(request: request)
    }
}

private nonisolated final class SlowMapSnapshotter: WorkoutMapSnapshotting, Sendable {
    let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let gate = TestCancellationGate()

    init() {
        let pair = AsyncStream<Void>.makeStream()
        started = pair.stream
        startedContinuation = pair.continuation
    }

    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        startedContinuation.yield()
        try await gate.suspendUntilCancelled()
        return try await BlankMapSnapshotter().makeSnapshot(request: request)
    }
}

private nonisolated final class ProfileProbeRecorder: Sendable {
    private let countBox = Mutex(0)

    var probeCount: Int {
        countBox.withLock { $0 }
    }

    func recordProbe() {
        countBox.withLock { $0 += 1 }
    }
}

private nonisolated struct ProbeRecordingProfileBuilder: RouteMetricProfileBuilding {
    let recorder: ProfileProbeRecorder
    private let base = RouteMetricProfileBuilder()

    func build(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        try base.build(
            routePoints: routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled
        )
    }

    func probe(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfileProbe {
        recorder.recordProbe()
        return try base.probe(
            routePoints: routePoints,
            context: context,
            policy: policy,
            isCancelled: isCancelled
        )
    }
}

private nonisolated final class CancellationProbeRecorder: Sendable {
    private struct State {
        var started = false
        var observedCancellation = false
    }

    let started: AsyncStream<Void>
    let cancellationObserved: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let cancellationContinuation: AsyncStream<Void>.Continuation
    private let state = Mutex(State())
    private let probeGate = DispatchSemaphore(value: 0)

    init() {
        let startedPair = AsyncStream<Void>.makeStream()
        started = startedPair.stream
        startedContinuation = startedPair.continuation
        let cancelledPair = AsyncStream<Void>.makeStream()
        cancellationObserved = cancelledPair.stream
        cancellationContinuation = cancelledPair.continuation
    }

    var didStart: Bool {
        state.withLock { $0.started }
    }

    var didObserveCancellation: Bool {
        state.withLock { $0.observedCancellation }
    }

    func markStarted() {
        state.withLock { $0.started = true }
        startedContinuation.yield()
    }

    func markObservedCancellation() {
        state.withLock { $0.observedCancellation = true }
        cancellationContinuation.yield()
    }

    func waitForStarted() async {
        guard !didStart else { return }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
    }

    func waitForObservedCancellation() async {
        guard !didObserveCancellation else { return }
        var iterator = cancellationObserved.makeAsyncIterator()
        _ = await iterator.next()
    }

    func waitForProbeRelease() {
        probeGate.wait()
    }

    func releaseProbe() {
        probeGate.signal()
    }
}

private nonisolated struct CancellationObservingProfileBuilder: RouteMetricProfileBuilding {
    let recorder: CancellationProbeRecorder
    private let base = RouteMetricProfileBuilder()

    func build(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        try base.build(
            routePoints: routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled
        )
    }

    func probe(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfileProbe {
        recorder.markStarted()
        recorder.waitForProbeRelease()
        guard isCancelled() else {
            throw CancellationProbeTestError.timedOut
        }
        recorder.markObservedCancellation()
        throw CancellationError()
    }
}

private enum CancellationProbeTestError: Error {
    case timedOut
}
