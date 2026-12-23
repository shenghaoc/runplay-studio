import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Holds every alignment until it is cancelled.
private nonisolated struct HeldAligner: RouteComparisonAligning {
    let worker = HeldWorker()

    func align(
        primary: RunWorkout,
        comparison: RunWorkout,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot {
        worker.hold(isCancelled: isCancelled)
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
        await vm.alignmentTask?.value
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
        await vm.alignmentTask?.value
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
        var requests: [Task<Void, Never>?] = []
        for distance in [2_500.0, 2_800] {
            let comparison = makeWorkout(distanceMeters: distance)
            vm.pairDidChange(
                pair: ComparisonPair(primary: primary, comparison: comparison),
                primaryContext: WorkoutAnalysisContext(workout: primary),
                comparisonContext: WorkoutAnalysisContext(workout: comparison)
            )
            requests.append(vm.alignmentTask)
            await aligner.worker.waitForStart()
        }
        // The superseded request ends, cleanup included, before the newer one is cancelled.
        await requests[0]?.value
        #expect(aligner.worker.cancellationCount == 1)

        vm.clear()
        await requests[1]?.value
        #expect(aligner.worker.cancellationCount == 2)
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
        await vm.alignmentTask?.value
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

}
