import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class AppStateComparisonTests: XCTestCase {

    func testSetComparisonRejectsSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "Primary")
        appState.workouts = [workout]
        appState.selectWorkout(workout)

        appState.comparisonViewModel.setComparison(workout)

        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
        XCTAssertNil(appState.comparisonViewModel.comparisonPair)
        XCTAssertFalse(appState.isComparing)
        XCTAssertEqual(appState.comparisonViewModel.comparisonSelectionMessage, "Choose a different run to compare.")
    }

    func testAvailableForComparisonExcludesSelectedWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.workouts = [primary, comparison]
        appState.selectWorkout(primary)

        XCTAssertEqual(appState.comparisonViewModel.availableForComparison.map(\.id), [comparison.id])
    }

    func testComparisonPairRejectsSameWorkoutEvenIfStateIsMutatedDirectly() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let workout = makeWorkout(name: "Primary")
        appState.workouts = [workout]
        appState.selectedWorkout = workout
        appState.comparisonViewModel.comparisonWorkout = workout

        XCTAssertNil(appState.comparisonViewModel.comparisonPair)
    }

    func testSetComparisonAcceptsDifferentWorkout() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.workouts = [primary, comparison]
        appState.selectWorkout(primary)

        appState.comparisonViewModel.setComparison(comparison)

        XCTAssertEqual(appState.comparisonViewModel.comparisonWorkout?.id, comparison.id)
        XCTAssertNotNil(appState.comparisonViewModel.comparisonPair)
        XCTAssertTrue(appState.isComparing)
        XCTAssertNil(appState.comparisonViewModel.comparisonSelectionMessage)
    }

    func testSetComparisonClampsSelectionToShorterReplacement() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary", distanceMeters: 10_000)
        let longComparison = makeWorkout(name: "Long", distanceMeters: 8_000)
        let shortComparison = makeWorkout(name: "Short", distanceMeters: 3_000)
        appState.workouts = [primary, longComparison, shortComparison]
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(longComparison)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 7_000

        appState.comparisonViewModel.setComparison(shortComparison)

        XCTAssertEqual(appState.comparisonViewModel.selectedComparisonDistanceMeters, 3_000, accuracy: 0.001)
        XCTAssertEqual(appState.comparisonViewModel.clampedComparisonDistanceMeters, 3_000, accuracy: 0.001)
        XCTAssertEqual(appState.comparisonViewModel.comparisonDistanceMetrics.selectedDistanceMeters, 3_000, accuracy: 0.001)
    }

    func testDefaultAppStateLoadsDemoComparisonWorkouts() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.start()

        XCTAssertGreaterThanOrEqual(appState.workouts.count, 2)
        XCTAssertEqual(appState.selectedWorkout?.displayName, "Morning Park Run")
        XCTAssertTrue(appState.workouts.contains { $0.displayName == "Morning Park Progression Run" })
        XCTAssertFalse(appState.comparisonViewModel.availableForComparison.isEmpty)
    }

    // MARK: - Delete Tests

    func testDeleteWorkoutRemovesFromList() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.workouts = [w1, w2]
        appState.selectWorkout(w1)

        await appState.deleteWorkout(w1)

        XCTAssertEqual(appState.workouts.count, 1)
        XCTAssertEqual(appState.workouts.first?.id, w2.id)
    }

    func testDeleteSelectedWorkoutSelectsNext() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.workouts = [w1, w2]
        appState.selectWorkout(w1)

        await appState.deleteWorkout(w1)

        XCTAssertEqual(appState.selectedWorkout?.id, w2.id)
    }

    func testDeleteComparisonWorkoutClearsComparison() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let primary = makeWorkout(name: "Primary")
        let comparison = makeWorkout(name: "Comparison")
        appState.workouts = [primary, comparison]
        appState.selectWorkout(primary)
        appState.comparisonViewModel.setComparison(comparison)

        await appState.deleteWorkout(comparison)

        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
        XCTAssertFalse(appState.isComparing)
    }

    func testDeleteLastWorkoutLeavesEmptyState() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "Only")
        appState.workouts = [w1]
        appState.selectWorkout(w1)

        await appState.deleteWorkout(w1)

        XCTAssertTrue(appState.workouts.isEmpty)
        XCTAssertNil(appState.selectedWorkout)
        XCTAssertTrue(appState.detectedSegments.isEmpty)
    }

    func testDeleteNonSelectedWorkoutDoesNotChangeSelection() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.workouts = [w1, w2]
        appState.selectWorkout(w1)

        await appState.deleteWorkout(w2)

        XCTAssertEqual(appState.selectedWorkout?.id, w1.id)
        XCTAssertEqual(appState.workouts.count, 1)
    }

    // MARK: - Delete + Comparison Combo

    func testDeleteSelectedWorkoutWhileComparingClearsComparison() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.workouts = [w1, w2]
        appState.selectWorkout(w1)
        appState.comparisonViewModel.setComparison(w2)

        await appState.deleteWorkout(w1)

        XCTAssertEqual(appState.selectedWorkout?.id, w2.id)
        XCTAssertFalse(appState.isComparing)
        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
        XCTAssertNil(appState.selectedSegment)
    }

    func testDeleteSelectedWorkoutWhileComparingDoesNotCarryComparisonToReplacementSelection() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        let w3 = makeWorkout(name: "C")
        appState.workouts = [w1, w2, w3]
        appState.selectWorkout(w1)
        appState.comparisonViewModel.setComparison(w3)
        appState.comparisonViewModel.selectedComparisonDistanceMeters = 500

        await appState.deleteWorkout(w1)

        XCTAssertEqual(appState.selectedWorkout?.id, w2.id)
        XCTAssertFalse(appState.isComparing)
        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
        XCTAssertNil(appState.comparisonViewModel.comparisonPair)
        XCTAssertEqual(appState.comparisonViewModel.selectedComparisonDistanceMeters, 0)
    }

    func testDeleteSelectedWorkoutCollisionWithComparison() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let w1 = makeWorkout(name: "A")
        let w2 = makeWorkout(name: "B")
        appState.workouts = [w1, w2]
        appState.selectWorkout(w1)
        appState.comparisonViewModel.setComparison(w2)

        // Delete w1 — new selection is w2, which equals comparisonWorkout
        await appState.deleteWorkout(w1)

        XCTAssertFalse(appState.isComparing)
        XCTAssertNil(appState.comparisonViewModel.comparisonWorkout)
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
