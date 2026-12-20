import Foundation
import Synchronization
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct WorkoutRouteMapViewModelTests {

    @Test func testInitialSolidMode() async throws {
        let workout = makeWorkout(pointCount: 30, withHR: true, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .solid
        vm.update(workout: workout, analysisContext: context)

        let presentation = try await waitForPresentation(vm)
        #expect(presentation.effectiveMode == .solid)
        #expect(!presentation.lines.isEmpty)
        #expect(presentation.lines.allSatisfy { $0.style == .primary })
    }

    @Test func testSelectingPace() async throws {
        let workout = makeWorkout(pointCount: 40, withHR: true, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .pace
        vm.update(workout: workout, analysisContext: context)

        let presentation = try await waitForPresentation(vm, mode: .pace)
        #expect(presentation.effectiveMode == .pace)
        #expect(presentation.profile != nil)
        #expect(presentation.lines.contains {
            if case .metric(let mode, _) = $0.style { return mode == .pace }
            return false
        })
    }

    @Test func testSelectingHeartRate() async throws {
        let workout = makeWorkout(pointCount: 40, withHR: true, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .heartRate
        vm.update(workout: workout, analysisContext: context)

        let presentation = try await waitForPresentation(vm, mode: .heartRate)
        #expect(presentation.effectiveMode == .heartRate)
    }

    @Test func testSelectingElevation() async throws {
        let workout = makeWorkout(pointCount: 40, withHR: true, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .correctedElevation
        vm.update(workout: workout, analysisContext: context)

        let presentation = try await waitForPresentation(vm, mode: .correctedElevation)
        #expect(presentation.effectiveMode == .correctedElevation)
    }

    @Test func testUnavailableHRFallsBackToSolid() async throws {
        let workout = makeWorkout(pointCount: 30, withHR: false, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .heartRate
        vm.update(workout: workout, analysisContext: context)

        let presentation = try await waitForPresentation(vm)
        #expect(presentation.effectiveMode == .solid)
        #expect(presentation.fallbackReason != nil)
        #expect(!vm.availability.heartRate)
    }

    @Test func testCacheHitDoesNotRebuildMeaningfully() async throws {
        let workout = makeWorkout(pointCount: 25, withHR: true, withAltitude: true)
        let context = WorkoutAnalysisContext(workout: workout)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .pace
        vm.update(workout: workout, analysisContext: context)
        let first = try await waitForPresentation(vm, mode: .pace)

        vm.update(workout: workout, analysisContext: context)
        // Cache hit is synchronous for matching key.
        #expect(vm.presentation?.key == first.key)
        #expect(!vm.isBuilding)
    }

    @Test func testAvailabilityProbeReusesInitialSelectedProfileWithoutRetainingAllProfiles() async throws {
        let workout = makeWorkout(pointCount: 40, withHR: true, withAltitude: true)
        let recorder = ProfileBuilderRecorder()
        let vm = WorkoutRouteMapViewModel(
            profileBuilder: RecordingProfileBuilder(recorder: recorder)
        )
        vm.preferredMode = .pace
        vm.update(workout: workout, analysisContext: WorkoutAnalysisContext(workout: workout))

        _ = try await waitForPresentation(vm, mode: .pace)
        #expect(recorder.probeCount == 1)
        #expect(recorder.buildModes.isEmpty, "Selected pace profile should come from the probe")

        vm.preferredMode = .heartRate
        _ = try await waitForPresentation(vm, mode: .heartRate)
        #expect(recorder.probeCount == 1, "Mode switches should reuse cached availability")
        #expect(
            recorder.buildModes == [.heartRate],
            "Later selections should build one profile instead of retaining all probe profiles"
        )
    }

    @Test func testChangingWorkoutSchedulesNewBuild() async throws {
        let a = makeWorkout(pointCount: 20, withHR: true, withAltitude: true)
        let b = makeWorkout(pointCount: 35, withHR: true, withAltitude: true)
        let vm = WorkoutRouteMapViewModel()
        vm.preferredMode = .pace
        vm.update(workout: a, analysisContext: WorkoutAnalysisContext(workout: a))
        _ = try await waitForPresentation(vm, mode: .pace)

        vm.update(workout: b, analysisContext: WorkoutAnalysisContext(workout: b))
        #expect(vm.presentation == nil, "A new workout must not retain the previous route while building")
        let second = try await waitForPresentation(vm, mode: .pace)
        #expect(second.key.workoutID == b.id)
    }

    @Test func testCancelledBuildCannotPublishQueuedResult() async throws {
        let workout = makeWorkout(pointCount: 40, withHR: true, withAltitude: true)
        let buildGate = BlockingBuildGate()
        let vm = WorkoutRouteMapViewModel(
            profileBuilder: CancellationIgnoringProfileBuilder(gate: buildGate),
            lineBuilder: CancellationIgnoringLineBuilder()
        )
        var started = buildGate.started.makeAsyncIterator()
        vm.preferredMode = .pace
        vm.update(workout: workout, analysisContext: WorkoutAnalysisContext(workout: workout))

        // Wait until the detached task entered the injected synchronous builder,
        // then cancel and only release the builder afterwards.
        _ = await started.next()
        let build = vm.buildTask
        vm.cancel()
        buildGate.release()
        await build?.value

        #expect(vm.presentation == nil)
        #expect(!vm.isBuilding)
    }

    // MARK: - Helpers

    private nonisolated final class BlockingBuildGate: Sendable {
        let started: AsyncStream<Void>
        private let startedContinuation: AsyncStream<Void>.Continuation
        private let semaphore = DispatchSemaphore(value: 0)
        private let entered = Mutex(false)

        init() {
            let pair = AsyncStream<Void>.makeStream()
            started = pair.stream
            startedContinuation = pair.continuation
        }

        func enter() {
            let isFirst = entered.withLock { value -> Bool in
                guard !value else { return false }
                value = true
                return true
            }
            guard isFirst else { return }
            startedContinuation.yield()
            semaphore.wait()
        }

        func release() {
            semaphore.signal()
        }
    }

    private nonisolated struct CancellationIgnoringProfileBuilder: RouteMetricProfileBuilding {
        let gate: BlockingBuildGate
        private let builder = RouteMetricProfileBuilder()

        func build(
            routePoints: [RoutePoint],
            context: WorkoutAnalysisContext,
            mode: WorkoutRouteColorMode,
            policy: RouteMetricColorPolicy,
            isCancelled: @Sendable () -> Bool
        ) throws -> RouteMetricProfile {
            gate.enter()
            return try builder.build(
                routePoints: routePoints,
                context: context,
                mode: mode,
                policy: policy,
                isCancelled: { false }
            )
        }

        func probe(
            routePoints: [RoutePoint],
            context: WorkoutAnalysisContext,
            policy: RouteMetricColorPolicy,
            isCancelled: @Sendable () -> Bool
        ) throws -> RouteMetricProfileProbe {
            gate.enter()
            return try builder.probe(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: { false }
            )
        }
    }

    private nonisolated final class ProfileBuilderRecorder: Sendable {
        private struct State {
            var probeCount = 0
            var buildModes: [WorkoutRouteColorMode] = []
        }

        private let state = Mutex(State())

        var probeCount: Int {
            state.withLock { $0.probeCount }
        }

        var buildModes: [WorkoutRouteColorMode] {
            state.withLock { $0.buildModes }
        }

        func recordProbe() {
            state.withLock { $0.probeCount += 1 }
        }

        func recordBuild(_ mode: WorkoutRouteColorMode) {
            state.withLock { $0.buildModes.append(mode) }
        }
    }

    private nonisolated struct RecordingProfileBuilder: RouteMetricProfileBuilding {
        let recorder: ProfileBuilderRecorder
        private let builder = RouteMetricProfileBuilder()

        func build(
            routePoints: [RoutePoint],
            context: WorkoutAnalysisContext,
            mode: WorkoutRouteColorMode,
            policy: RouteMetricColorPolicy,
            isCancelled: @Sendable () -> Bool
        ) throws -> RouteMetricProfile {
            recorder.recordBuild(mode)
            return try builder.build(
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
            return try builder.probe(
                routePoints: routePoints,
                context: context,
                policy: policy,
                isCancelled: isCancelled
            )
        }
    }

    private nonisolated struct CancellationIgnoringLineBuilder: RouteMetricMapLineBuilding {
        private let builder = RouteMetricMapLineBuilder()

        func build(
            routePoints: [RoutePoint],
            profile: RouteMetricProfile,
            idPrefix: String,
            policy: RouteMetricColorPolicy,
            isCancelled: @Sendable () -> Bool
        ) throws -> RouteMetricMapLineBuildResult {
            try builder.build(
                routePoints: routePoints,
                profile: profile,
                idPrefix: idPrefix,
                policy: policy,
                isCancelled: { false }
            )
        }
    }

    private func waitForPresentation(
        _ vm: WorkoutRouteMapViewModel,
        mode: WorkoutRouteColorMode? = nil
    ) async throws -> WorkoutRouteMapPresentation {
        await vm.buildTask?.value
        guard let presentation = vm.presentation, !vm.isBuilding else {
            Issue.record("No map presentation after build")
            throw CancellationError()
        }
        if let mode,
           presentation.key.mode != mode,
           presentation.effectiveMode != mode,
           presentation.fallbackReason == nil {
            Issue.record("Expected map presentation for \(mode), got \(presentation.effectiveMode)")
            throw CancellationError()
        }
        return presentation
    }

    private func makeWorkout(
        pointCount: Int,
        withHR: Bool,
        withAltitude: Bool
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var elapsed = 0.0
        let step = 50.0
        for i in 0..<pointCount {
            let t = Double(i) / Double(max(1, pointCount - 1))
            let pace = 280.0 + 100.0 * t
            if i > 0 { elapsed += (step / 1000.0) * pace }
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 37.77 + Double(i) * step / 111_320.0,
                longitude: -122.42,
                altitudeMeters: withAltitude ? 50 + Double(i) * 2 : nil,
                distanceFromStartMeters: Double(i) * step,
                elapsedSeconds: elapsed,
                heartRateBPM: withHR ? 130 + 40 * t : nil,
                routeSegmentIndex: 0
            ))
        }
        return RunWorkout(routePoints: points)
    }
}
