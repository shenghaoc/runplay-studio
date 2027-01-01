import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct AppStateComparisonTests {

    @Test func testSetComparisonRejectsSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "Primary")
        appState.showLibrary([workout])
        appState.selectWorkout(workout)

        appState.comparisonViewModel.setComparison(workout)

        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
        #expect(appState.comparisonViewModel.comparisonPair == nil)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.comparisonViewModel.comparisonSelectionMessage == "Choose a different run to compare.")
    }

    @Test func testAvailableForComparisonExcludesSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.showLibrary([primary, comparison])
        appState.selectWorkout(primary)

        #expect(appState.comparisonViewModel.availableForComparison.map(\.id) == [comparison.id])
    }

    /// The menu has the order of the sidebar, and keeps the open run in its
    /// place. Before, it had the library order without the open run.
    @Test func testComparisonMenuHasTheSidebarOrderWithTheOpenRun() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let runs = [3, 1, 4, 2].map { day in
            RunWorkout(metadata: WorkoutMetadata(
                name: "Same Name", startDate: Date(timeIntervalSince1970: Double(day) * 86_400)
            ))
        }
        appState.showLibrary(runs)
        appState.libraryOrganization.favoriteWorkoutIDs = [runs[1].id]
        appState.selectWorkout(runs[0])

        let menu = appState.comparisonViewModel.comparisonMenuRuns
        let sidebar = WorkoutLibrarySidebarPolicy.sidebarSections(
            workouts: appState.workouts, favoriteIDs: [runs[1].id], selectedWorkoutID: runs[0].id
        )
        #expect(menu.favorites.map(\.id) == [runs[1].id])
        #expect(menu.others.map(\.id) == [runs[2].id, runs[0].id, runs[3].id])
        #expect(menu.favorites == sidebar.favorites)
        #expect(menu.others == sidebar.recent)
        #expect(appState.comparisonViewModel.availableForComparison.map(\.id) == [runs[1].id, runs[2].id, runs[3].id])
    }

    @Test func testComparisonPairRejectsSameWorkoutEvenIfStateIsMutatedDirectly() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "Primary")
        appState.showLibrary([workout])
        appState.selectedWorkout = workout
        appState.comparisonViewModel.comparisonWorkout = workout

        #expect(appState.comparisonViewModel.comparisonPair == nil)
    }

    @Test func testSetComparisonAcceptsDifferentWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.showLibrary([primary, comparison])
        appState.selectWorkout(primary)

        appState.comparisonViewModel.setComparison(comparison)

        #expect(appState.comparisonViewModel.comparisonWorkout?.id == comparison.id)
        #expect(appState.comparisonViewModel.comparisonPair != nil)
        #expect(appState.workspaceMode == .comparison)
        #expect(appState.comparisonViewModel.comparisonSelectionMessage == nil)
    }

    @Test func testSetComparisonClampsSelectionToShorterReplacement() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary", distanceMeters: 10_000)
        let longComparison = makeWorkout(name: "Long", distanceMeters: 8_000)
        let shortComparison = makeWorkout(name: "Short", distanceMeters: 3_000)
        appState.showLibrary([primary, longComparison, shortComparison])
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(longComparison)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 7_000

        appState.comparisonViewModel.setComparison(shortComparison)

        #expect(abs(appState.comparisonViewModel.selectedComparisonDistanceMeters - 3_000) <= 0.001)
        #expect(abs(appState.comparisonViewModel.clampedComparisonDistanceMeters - 3_000) <= 0.001)
        #expect(abs(appState.comparisonViewModel.comparisonDistanceMetrics.selectedDistanceMeters - 3_000) <= 0.001)
    }

    @Test func testDefaultAppStateLoadsDemoComparisonWorkouts() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()

        #expect(appState.workouts.count >= 2)
        #expect(appState.selectedWorkout?.displayName == "Morning Park Run")
        #expect(appState.workouts.contains { $0.displayName == "Morning Park Progression Run" })
        #expect(!appState.comparisonViewModel.availableForComparison.isEmpty)
    }

    // MARK: - Delete Tests

    @Test func testDeleteComparisonWorkoutClearsComparison() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.showLibrary([primary, comparison])
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(comparison)

        await appState.deleteWorkout(id: comparison.id)

        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
        #expect(appState.workspaceMode != .comparison)
    }

    @Test func testDeleteLastWorkoutLeavesEmptyState() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "Only")
        appState.showLibrary([w1])
        appState.selectWorkout(w1)

        await appState.deleteWorkout(id: w1.id)

        #expect(appState.workouts.isEmpty)
        #expect(appState.selectedWorkout == nil)
        #expect(appState.detectedSegments.isEmpty)
    }

    @Test func testDeleteNonSelectedWorkoutDoesNotChangeSelection() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.showLibrary([w1, w2])
        appState.selectWorkout(w1)

        await appState.deleteWorkout(id: w2.id)

        #expect(appState.selectedWorkout?.id == w1.id)
        #expect(appState.workouts.count == 1)
    }

    // MARK: - Delete + Comparison Combo

    @Test func testDeleteSelectedWorkoutWhileComparingClearsComparison() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.showLibrary([w1, w2])
        appState.selectWorkout(w1)
        appState.comparisonViewModel.setComparison(w2)

        await appState.deleteWorkout(id: w1.id)

        #expect(appState.selectedWorkout?.id == w2.id)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
        #expect(appState.selectedSegment == nil)
    }

    @Test func testDeleteSelectedWorkoutWhileComparingDoesNotCarryComparisonToReplacementSelection() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        let w3 = makeWorkout(name: "C")
        appState.showLibrary([w1, w2, w3])
        appState.selectWorkout(w1)
        appState.comparisonViewModel.setComparison(w3)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 500

        await appState.deleteWorkout(id: w1.id)

        #expect(appState.selectedWorkout?.id == w2.id)
        #expect(appState.workspaceMode != .comparison)
        #expect(appState.comparisonViewModel.comparisonWorkout == nil)
        #expect(appState.comparisonViewModel.comparisonPair == nil)
        #expect(appState.comparisonViewModel.selectedComparisonDistanceMeters == 0)
    }

    private func makeWorkout(name: String, distanceMeters: Double = 0) -> RunWorkout {
        let routePoints: [RoutePoint]
        if distanceMeters > 0 {
            routePoints = [
                makePoint(distanceMeters: 0, longitude: 103.8),
                makePoint(distanceMeters: distanceMeters, longitude: 103.9)
            ]
        } else {
            routePoints = []
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: name, activityType: "running"),
            routePoints: routePoints
        )
    }

    private func makePoint(distanceMeters: Double, longitude: Double) -> RoutePoint {
        RoutePoint(
            timestamp: Date(timeIntervalSince1970: distanceMeters),
            latitude: 1.3,
            longitude: longitude,
            altitudeMeters: 10,
            distanceFromStartMeters: distanceMeters,
            elapsedSeconds: distanceMeters / 3,
            speedMetersPerSecond: 3,
            paceSecondsPerKilometer: 333,
            heartRateBPM: 140,
            cadence: 170,
            horizontalAccuracy: 5
        )
    }
}
