import Foundation
import RunPlayCore
import Synchronization
import Testing
@testable import RunPlayStudio

/// Holds every alignment until it is cancelled, for at most five seconds.
private nonisolated final class HeldAligner: RouteComparisonAligning {
    struct Counts: Equatable {
        var started = 0
        var cancelled = 0
    }

    private let state = Mutex(Counts())
    var counts: Counts { state.withLock { $0 } }

    func align(
        primary: RunWorkout,
        comparison: RunWorkout,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot {
        state.withLock { $0.started += 1 }
        let deadline = Date().addingTimeInterval(5)
        while !isCancelled(), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if isCancelled() { state.withLock { $0.cancelled += 1 } }
        return .unavailable(reason: .cancelled)
    }
}

@Suite struct ComparisonViewModelTests {

    @Test func testInitialModeIsDistance() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        #expect(vm.alignmentMode == .distance)
        #expect(vm.routeAlignmentLoadState == .idle)
    }

    @Test func testCacheHitAvoidsReload() async {
        let primary = makeWorkout(distanceMeters: 2_500)
        let comparison = makeWorkout(distanceMeters: 2_500)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.setAlignmentMode(
            .routeAware,
            pair: pair,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )
        await waitUntil(timeout: 5) {
            vm.routeAlignmentLoadState == .ready || {
                if case .unavailable = vm.routeAlignmentLoadState { return true }
                return false
            }()
        }
        let firstSnapshot = vm.routeAlignmentSnapshot
        // Second ensure should hit cache and stay ready without loading flicker.
        vm.ensureRouteAlignment(
            pair: pair,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )
        #expect(vm.routeAlignmentLoadState != .loading)
        #expect(
            vm.routeAlignmentSnapshot?.totalAlignedDistanceMeters == firstSnapshot?.totalAlignedDistanceMeters
        )
    }

    @Test func testPairChangeClearsPreviousAlignment() async {
        let a = makeWorkout(distanceMeters: 2_500)
        let b = makeWorkout(distanceMeters: 2_500)
        let c = makeWorkout(distanceMeters: 2_800)
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.setComparisonAlignmentMode(.routeAware)
        vm.pairDidChange(
            pair: ComparisonPair(primary: a, comparison: b),
            primaryContext: WorkoutAnalysisContext(workout: a),
            comparisonContext: WorkoutAnalysisContext(workout: b)
        )
        await waitUntil(timeout: 5) {
            vm.routeAlignmentSnapshot != nil || {
                if case .unavailable = vm.routeAlignmentLoadState { return true }
                return false
            }()
        }
        #expect(vm.routeAlignmentLoadState == .ready, "precondition: first pair aligned")
        #expect(vm.routeAlignmentSnapshot != nil, "precondition: first pair published a snapshot")
        vm.selectedAlignedProgressMeters = 100
        vm.pairDidChange(
            pair: ComparisonPair(primary: a, comparison: c),
            primaryContext: WorkoutAnalysisContext(workout: a),
            comparisonContext: WorkoutAnalysisContext(workout: c)
        )
        // Immediately after the pair change the previous pair's ready snapshot is gone.
        // The new pair is a cache miss, so its alignment is loading.
        #expect(vm.routeAlignmentSnapshot == nil)
        #expect(vm.routeAlignmentLoadState == .loading)
        #expect(vm.alignedChartPoints.isEmpty)
        #expect(vm.selectedAlignedProgressMeters == 0)
    }

    @Test func testSupersededCleanupLeavesTheNewerAlignmentCancellable() async {
        let aligner = HeldAligner()
        let vm = ComparisonViewModel(aligner: aligner, announcementPolicy: .silent())
        vm.setComparisonAlignmentMode(.routeAware)
        let primary = makeWorkout(distanceMeters: 2_500)
        for (index, distance) in [2_500.0, 2_800].enumerated() {
            let comparison = makeWorkout(distanceMeters: distance)
            vm.pairDidChange(
                pair: ComparisonPair(primary: primary, comparison: comparison),
                primaryContext: WorkoutAnalysisContext(workout: primary),
                comparisonContext: WorkoutAnalysisContext(workout: comparison)
            )
            await waitUntil(timeout: 5) { aligner.counts == HeldAligner.Counts(started: index + 1, cancelled: index) }
        }
        #expect(aligner.counts == HeldAligner.Counts(started: 2, cancelled: 1), "the newer pair superseded the first")
        // Let the first request finish its cleanup before the second is cancelled.
        for _ in 0..<100 { await Task.yield() }

        vm.clear()
        await waitUntil(timeout: 5) { aligner.counts.cancelled == 2 }
        #expect(aligner.counts.cancelled == 2)
        #expect(vm.routeAlignmentLoadState == .idle)
    }

    @Test func testSliderMovementDoesNotChangeLoadState() async {
        let primary = makeWorkout(distanceMeters: 3_000)
        let comparison = makeWorkout(distanceMeters: 3_000)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.setAlignmentMode(
            .routeAware,
            pair: pair,
            primaryContext: WorkoutAnalysisContext(workout: primary),
            comparisonContext: WorkoutAnalysisContext(workout: comparison)
        )
        await waitUntil(timeout: 5) {
            vm.routeAlignmentLoadState == .ready
        }
        #expect(vm.alignmentMode == .routeAware)
        #expect(vm.routeAlignmentLoadState == .ready, "precondition: alignment ready before slider stress")
        let before = vm.routeAlignmentLoadState
        for i in 0..<100 {
            vm.selectedAlignedProgressMeters = Double(i) * 10
            vm.clampAlignedProgress()
        }
        #expect(vm.routeAlignmentLoadState == before)
    }

    @Test func testAlignedProgressClamping() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.selectedAlignedProgressMeters = -10
        vm.clampAlignedProgress()
        #expect(vm.selectedAlignedProgressMeters == 0)
        vm.selectedAlignedProgressMeters = .nan
        vm.clampAlignedProgress()
        #expect(vm.selectedAlignedProgressMeters == 0)
    }

    @Test func testLoadingSliderReconciliationDoesNotOverwriteRestoredProgress() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.selectedAlignedProgressMeters = 1_000

        vm.setAlignedProgressFromUser(0)

        #expect(vm.selectedAlignedProgressMeters == 1_000)
    }

    @Test func testAppStateDistanceModeParity() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(distanceMeters: 5_000)
        let comparison = makeWorkout(distanceMeters: 4_000)
        appState.showLibrary([primary, comparison])
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(comparison)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 2_500
        #expect(appState.comparisonViewModel.alignmentMode == .distance)
        #expect(abs(appState.comparisonViewModel.clampedComparisonDistanceMeters - 2_500) <= 0.01)
        #expect(abs(appState.comparisonViewModel.comparisonDistanceMetrics.selectedDistanceMeters - 2_500) <= 0.01)
        #expect(!appState.comparisonViewModel.comparisonMetrics.isEmpty)
    }

    // MARK: - Helpers

    private func makeWorkout(distanceMeters: Double) -> RunWorkout {
        let start = Date()
        var points: [RoutePoint] = []
        var d = 0.0
        while d <= distanceMeters {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(d / 3),
                latitude: 37.7749 + d / 111_000,
                longitude: -122.4194,
                distanceFromStartMeters: d,
                elapsedSeconds: d / 3,
                paceSecondsPerKilometer: 300
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + 25)
        }
        return RunWorkout(routePoints: points)
    }

    private func waitUntil(timeout: TimeInterval, condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
