import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@MainActor
@Suite struct PersonalHeatmapNavigationTests {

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

    @Test func testEnteringHeatmapSetsWorkspaceMode() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w = makeWorkout(name: "A")
        appState.showLibrary([w])
        appState.selectWorkout(w)

        appState.navigation.showPersonalHeatmap()

        #expect(appState.workspaceMode == .personalHeatmap)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.selectedWorkout?.id == w.id)
    }

    @Test func testSelectingWorkoutExitsHeatmap() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()
        #expect(appState.workspaceMode == .personalHeatmap)

        appState.selectWorkout(b)

        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == b.id)
    }

    @Test func testEnteringComparisonExitsHeatmap() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        appState.comparisonViewModel.setComparison(b)

        #expect(appState.workspaceMode == .comparison)
        #expect(appState.workspaceMode == .comparison)
        #expect(appState.workspaceMode != .personalHeatmap)
    }

    @Test func testLeavingComparisonReturnsToWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.comparisonViewModel.setComparison(b)

        appState.comparisonViewModel.clearComparison()

        #expect(appState.workspaceMode == .workout)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.selectedWorkout?.id == a.id)
    }

    @Test func testNoInvalidWorkspaceCombinations() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.comparisonViewModel.setComparison(b)
        #expect(appState.workspaceMode == .comparison)

        appState.navigation.showPersonalHeatmap()
        #expect(appState.workspaceMode == .personalHeatmap)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
    }

    @Test func testDeletionWhileHeatmapVisibleStaysOnHeatmap() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        appState.showLibrary([a, b])
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        await appState.deleteWorkout(id: a.id)

        #expect(appState.workspaceMode == .personalHeatmap)
        #expect(appState.workouts.count == 1)
        #expect(appState.selectedWorkout?.id == b.id)
    }

    @Test func testHeatmapAndComparisonAreMutuallyExclusiveViaEmptyComparison() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)
        appState.navigation.showPersonalHeatmap()

        appState.comparisonViewModel.enterEmptyComparisonMode()

        #expect(appState.workspaceMode == .comparison)
        #expect(appState.workspaceMode == .comparison)
    }

    @Test func testSidebarSelectionReflectsHeatmapWorkspace() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)
        #expect(appState.navigation.sidebarSelection == .workout(a.id))

        appState.navigation.showPersonalHeatmap()
        #expect(appState.navigation.sidebarSelection == .personalHeatmap)

        appState.navigation.applySidebarSelection(.workout(a.id))
        #expect(appState.workspaceMode == .workout)
        #expect(appState.selectedWorkout?.id == a.id)
        #expect(appState.navigation.sidebarSelection == .workout(a.id))
    }

    @Test func testApplySidebarSelectionOpensHeatmapWithoutClearingSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)

        appState.navigation.applySidebarSelection(.personalHeatmap)

        #expect(appState.workspaceMode == .personalHeatmap)
        #expect(appState.selectedWorkout?.id == a.id)
        #expect(appState.navigation.sidebarSelection == .personalHeatmap)
    }

    @Test func testWorkspaceMenuCommandOpensHeatmapWithoutClearingSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let a = makeWorkout(name: "A")
        appState.showLibrary([a])
        appState.selectWorkout(a)

        appState.navigation.handleWorkspaceCommand(.showPersonalHeatmap)

        #expect(appState.workspaceMode == .personalHeatmap)
        #expect(appState.selectedWorkout?.id == a.id)
    }
}
