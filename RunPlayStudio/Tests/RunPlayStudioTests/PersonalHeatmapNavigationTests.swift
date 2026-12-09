import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class PersonalHeatmapNavigationTests: XCTestCase {

    private func makeWorkout(name: String, distanceMeters: Double = 1_000) -> RunWorkout {
        let points = [
            RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                latitude: 1.3,
                longitude: 103.8,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_700_000_100),
                latitude: 1.31,
                longitude: 103.9,
                distanceFromStartMeters: distanceMeters,
                elapsedSeconds: distanceMeters / 3
            )
        ]
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, activityType: "running"),
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: distanceMeters, totalElapsedSeconds: distanceMeters / 3)
        )
    }

    func testEnteringHeatmapSetsWorkspaceMode() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w = makeWorkout(name: "A")
        appState.workouts = [w]
        appState.selectWorkout(w)

        appState.navigation.showPersonalHeatmap()

        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
        XCTAssertFalse(appState.isComparing)
        XCTAssertEqual(appState.selectedWorkout?.id, w.id)
    }

    func testSelectingWorkoutExitsHeatmap() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.workouts = [a, b]
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()
        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)

        appState.selectWorkout(b)

        XCTAssertEqual(appState.workspaceMode, .workout)
        XCTAssertEqual(appState.selectedWorkout?.id, b.id)
    }

    func testEnteringComparisonExitsHeatmap() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.workouts = [a, b]
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        appState.comparisonViewModel.setComparison(b)

        XCTAssertEqual(appState.workspaceMode, .comparison)
        XCTAssertTrue(appState.isComparing)
        XCTAssertNotEqual(appState.workspaceMode, .personalHeatmap)
    }

    func testLeavingComparisonReturnsToWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.workouts = [a, b]
        appState.selectWorkout(a)
        appState.comparisonViewModel.setComparison(b)

        appState.comparisonViewModel.clearComparison()

        XCTAssertEqual(appState.workspaceMode, .workout)
        XCTAssertFalse(appState.isComparing)
        XCTAssertEqual(appState.selectedWorkout?.id, a.id)
    }

    func testNoInvalidWorkspaceCombinations() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.workouts = [a, b]
        appState.selectWorkout(a)
        appState.comparisonViewModel.setComparison(b)
        XCTAssertTrue(appState.isComparing)

        appState.navigation.showPersonalHeatmap()
        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
        XCTAssertFalse(appState.isComparing)
        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
    }

    func testSelectedWorkoutRemainsWhileHeatmapVisible() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.workouts = [a]
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        XCTAssertEqual(appState.selectedWorkout?.id, a.id)
        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
    }

    func testDeletionWhileHeatmapVisibleStaysOnHeatmap() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.workouts = [a, b]
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        await appState.deleteWorkout(a)

        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
        XCTAssertEqual(appState.workouts.count, 1)
        XCTAssertEqual(appState.selectedWorkout?.id, b.id)
    }

    func testHeatmapAndComparisonAreMutuallyExclusiveViaEmptyComparison() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.workouts = [a]
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        appState.comparisonViewModel.enterEmptyComparisonMode()

        XCTAssertEqual(appState.workspaceMode, .comparison)
        XCTAssertTrue(appState.isComparing)
    }

    func testSidebarSelectionReflectsHeatmapWorkspace() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.workouts = [a]
        appState.selectWorkout(a)
        XCTAssertEqual(appState.navigation.sidebarSelection, .workout(a.id))

        appState.navigation.showPersonalHeatmap()
        XCTAssertEqual(appState.navigation.sidebarSelection, .personalHeatmap)

        appState.navigation.applySidebarSelection(.workout(a.id))
        XCTAssertEqual(appState.workspaceMode, .workout)
        XCTAssertEqual(appState.selectedWorkout?.id, a.id)
        XCTAssertEqual(appState.navigation.sidebarSelection, .workout(a.id))
    }

    func testApplySidebarSelectionOpensHeatmapWithoutClearingSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.workouts = [a]
        appState.selectWorkout(a)

        appState.navigation.applySidebarSelection(.personalHeatmap)

        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
        XCTAssertEqual(appState.selectedWorkout?.id, a.id)
        XCTAssertEqual(appState.navigation.sidebarSelection, .personalHeatmap)
    }

    func testWorkspaceMenuCommandOpensHeatmapWithoutClearingSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.workouts = [a]
        appState.selectWorkout(a)

        appState.navigation.handleWorkspaceCommand(.showPersonalHeatmap)

        XCTAssertEqual(appState.workspaceMode, .personalHeatmap)
        XCTAssertEqual(appState.selectedWorkout?.id, a.id)
    }
}
