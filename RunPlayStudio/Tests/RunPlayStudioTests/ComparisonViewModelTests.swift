import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class ComparisonViewModelTests: XCTestCase {

    func testInitialModeIsDistance() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        XCTAssertEqual(vm.alignmentMode, .distance)
        XCTAssertEqual(vm.routeAlignmentLoadState, .idle)
    }

    func testCacheHitAvoidsReload() async {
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
        XCTAssertNotEqual(vm.routeAlignmentLoadState, .loading)
        XCTAssertEqual(
            vm.routeAlignmentSnapshot?.totalAlignedDistanceMeters,
            firstSnapshot?.totalAlignedDistanceMeters
        )
    }

    func testPairChangeClearsPreviousAlignment() async {
        let a = makeWorkout(distanceMeters: 2_500)
        let b = makeWorkout(distanceMeters: 2_500)
        let c = makeWorkout(distanceMeters: 2_800)
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.restoreAlignmentMode(.routeAware)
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
        XCTAssertEqual(vm.routeAlignmentLoadState, .ready, "precondition: first pair aligned")
        XCTAssertNotNil(vm.routeAlignmentSnapshot, "precondition: first pair published a snapshot")
        vm.selectedAlignedProgressMeters = 100
        vm.pairDidChange(
            pair: ComparisonPair(primary: a, comparison: c),
            primaryContext: WorkoutAnalysisContext(workout: a),
            comparisonContext: WorkoutAnalysisContext(workout: c)
        )
        // Immediately after the pair change the previous pair's ready snapshot is gone.
        // The new pair is a cache miss, so its alignment is loading.
        XCTAssertNil(vm.routeAlignmentSnapshot)
        XCTAssertEqual(vm.routeAlignmentLoadState, .loading)
        XCTAssertTrue(vm.alignedChartPoints.isEmpty)
        XCTAssertEqual(vm.selectedAlignedProgressMeters, 0)
    }

    func testSliderMovementDoesNotChangeLoadState() async {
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
        XCTAssertEqual(vm.alignmentMode, .routeAware)
        XCTAssertEqual(vm.routeAlignmentLoadState, .ready, "precondition: alignment ready before slider stress")
        let before = vm.routeAlignmentLoadState
        for i in 0..<100 {
            vm.selectedAlignedProgressMeters = Double(i) * 10
            vm.clampAlignedProgress()
        }
        XCTAssertEqual(vm.routeAlignmentLoadState, before)
    }

    func testAlignedProgressClamping() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.selectedAlignedProgressMeters = -10
        vm.clampAlignedProgress()
        XCTAssertEqual(vm.selectedAlignedProgressMeters, 0)
        vm.selectedAlignedProgressMeters = .nan
        vm.clampAlignedProgress()
        XCTAssertEqual(vm.selectedAlignedProgressMeters, 0)
    }

    func testLoadingSliderReconciliationDoesNotOverwriteRestoredProgress() {
        let vm = ComparisonViewModel(announcementPolicy: .silent())
        vm.selectedAlignedProgressMeters = 1_000

        vm.setAlignedProgressFromUser(0)

        XCTAssertEqual(vm.selectedAlignedProgressMeters, 1_000)
    }

    func testAppStateDistanceModeParity() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(distanceMeters: 5_000)
        let comparison = makeWorkout(distanceMeters: 4_000)
        appState.showLibrary([primary, comparison])
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(comparison)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 2_500
        XCTAssertEqual(appState.comparisonViewModel.alignmentMode, .distance)
        XCTAssertEqual(appState.comparisonViewModel.clampedComparisonDistanceMeters, 2_500, accuracy: 0.01)
        XCTAssertEqual(appState.comparisonViewModel.comparisonDistanceMetrics.selectedDistanceMeters, 2_500, accuracy: 0.01)
        XCTAssertFalse(appState.comparisonViewModel.comparisonMetrics.isEmpty)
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
