import Testing
import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class ReplayControllerTests: XCTestCase {

    var controller: ReplayController!
    var workout: RunWorkout!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            controller = ReplayController()
            workout = createSampleWorkout()
            controller.load(workout)
        }
    }

    func testInitialState() {
        XCTAssertEqual(controller.state.playbackState, .stopped)
        XCTAssertEqual(controller.state.currentTime, 0)
        XCTAssertEqual(controller.state.currentDistance, 0)
        XCTAssertEqual(controller.state.currentPointIndex, 0)
        XCTAssertEqual(controller.state.playbackSpeed, 1.0)
        XCTAssertGreaterThan(controller.state.totalDuration, 0)
        XCTAssertGreaterThan(controller.state.totalDistance, 0)
        XCTAssertTrue(controller.hasPlayableTimeline)
        XCTAssertNotNil(controller.currentRoutePoint)
        XCTAssertEqual(controller.currentRoutePoint?.id, workout.routePoints[0].id)
    }

    func testWorkoutWithoutRouteHasNoPlayableTimeline() {
        controller.load(
            RunWorkout(
                routePoints: [],
                summary: RunSummary(totalElapsedSeconds: 600)
            )
        )

        XCTAssertFalse(controller.hasPlayableTimeline)
        XCTAssertFalse(controller.isPlaying)
    }

    func testLoadStopsActivePlaybackTimer() {
        controller.play()
        XCTAssertTrue(controller.hasActiveTimer)

        controller.load(createSampleWorkout())

        XCTAssertFalse(controller.hasActiveTimer)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.state.playbackState, .stopped)
    }

    func testSeekToTime() {
        let halfTime = controller.state.totalDuration / 2
        controller.seekToTime(halfTime)

        XCTAssertEqual(controller.state.currentTime, halfTime, accuracy: 1)
        XCTAssertGreaterThan(controller.state.currentPointIndex, 0)
        XCTAssertGreaterThan(controller.state.currentDistance, 0)
    }

    func testSeekToDistance() {
        let halfDist = controller.state.totalDistance / 2
        controller.seekToDistance(halfDist)

        XCTAssertEqual(controller.state.currentDistance, halfDist, accuracy: 10)
    }

    func testPlayPauseToggle() {
        XCTAssertFalse(controller.isPlaying)

        controller.togglePlayPause()
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(controller.state.playbackState, .playing)

        controller.togglePlayPause()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.state.playbackState, .paused)
    }

    func testSeekBySecondsClamps() {
        controller.seekBySeconds(5)
        XCTAssertEqual(controller.state.currentTime, 5, accuracy: 1)

        controller.seekBySeconds(-100_000)
        XCTAssertEqual(controller.state.currentTime, 0, accuracy: 0.01)

        controller.seekBySeconds(controller.state.totalDuration + 100)
        XCTAssertEqual(controller.state.currentTime, controller.state.totalDuration, accuracy: 1)
    }

    func testSlowerAndFasterUseSupportedOptions() {
        controller.setSpeed(1.0)
        XCTAssertEqual(controller.faster(), 2.0)
        XCTAssertEqual(controller.faster(), 4.0)
        XCTAssertEqual(controller.slower(), 2.0)
        controller.setSpeed(0.25)
        XCTAssertEqual(controller.slower(), 0.25)
        controller.setSpeed(8.0)
        XCTAssertEqual(controller.faster(), 8.0)
    }

    func testRestartResetsAndPauses() {
        controller.play()
        controller.seekToTime(controller.state.totalDuration / 2)
        controller.restart()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.state.currentTime, 0, accuracy: 0.01)
        XCTAssertEqual(controller.state.currentDistance, 0)
        XCTAssertEqual(controller.state.currentPointIndex, 0)
        XCTAssertEqual(controller.state.playbackState, .stopped)
    }

    func testStepForward() {
        let initialIndex = controller.state.currentPointIndex
        controller.stepForward()
        XCTAssertEqual(controller.state.currentPointIndex, initialIndex + 1)
        XCTAssertEqual(controller.currentRoutePoint?.id, workout.routePoints[initialIndex + 1].id)
    }

    func testStepBackward() {
        controller.seekToTime(controller.state.totalDuration / 2)
        let midIndex = controller.state.currentPointIndex
        XCTAssertGreaterThan(midIndex, 0)
        controller.stepBackward()
        XCTAssertEqual(controller.state.currentPointIndex, midIndex - 1)
    }

    func testSelectedMetricsAfterSeek() {
        controller.seekToTime(500)
        let metrics = controller.selectedMetrics
        XCTAssertNotNil(metrics.elapsedSeconds)
        // Should be close to 500 seconds (within a few seconds due to discrete points)
        XCTAssertEqual(metrics.elapsedSeconds!, 500, accuracy: 30)
        XCTAssertNotNil(metrics.distanceMeters)
        XCTAssertGreaterThan(metrics.distanceMeters!, 0)
        XCTAssertTrue(metrics.distanceMeters!.isFinite)
        // Formatted as MM:SS, with the distance and pace units.
        XCTAssertTrue(metrics.formattedElapsed.contains(":"))
        XCTAssertTrue(metrics.formattedDistance.contains("km"))
        XCTAssertTrue(metrics.formattedPace.contains("/km"))
    }

    func testSelectedMetricsHandlesMissingData() {
        // Workout without HR data
        let noHRWorkout = createSampleWorkout()
        controller.load(noHRWorkout)
        controller.seekToTime(500)

        let metrics = controller.selectedMetrics
        // Should not crash, HR should be nil
        XCTAssertNil(metrics.heartRateBPM)
    }

    func testRepeatedTimestampsDoNotCrash() {
        // Create workout with repeated timestamps
        let points = (0..<10).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749 + Double(i) * 0.001,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(i) * 100,
                elapsedSeconds: 0 // All same time
            )
        }
        let repeatedWorkout = RunWorkout(routePoints: points)
        controller.load(repeatedWorkout)
        controller.seekToTime(0)

        // Points that share one elapsed time still give a current point at time 0.
        XCTAssertNotNil(controller.currentRoutePoint)
        XCTAssertEqual(controller.selectedMetrics.elapsedSeconds, 0)
    }

    func testShortRouteDoesNotCrash() {
        let points = [
            RoutePoint(timestamp: Date(), latitude: 37.7749, longitude: -122.4194, altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: Date(), latitude: 37.7750, longitude: -122.4193, altitudeMeters: 15, distanceFromStartMeters: 100, elapsedSeconds: 30)
        ]
        let shortWorkout = RunWorkout(routePoints: points)
        controller.load(shortWorkout)

        // Should not crash on any seek
        controller.seekToTime(0)
        controller.seekToTime(15)
        controller.seekToTime(30)
        controller.seekToTime(100) // Beyond end

        // A seek beyond the end lands on the final point.
        XCTAssertEqual(controller.state.currentPointIndex, 1)
        XCTAssertEqual(controller.selectedMetrics.distanceMeters, 100)
    }

    // MARK: - Playback Tick (advancePlayback)

    func testAdvancePlaybackRespectsSpeedMultiplier() {
        controller.setSpeed(4.0)
        controller.play()

        controller.advancePlayback(by: 1.0) // 1 second wall-clock
        let at4x = controller.state.currentTime

        controller.stop()
        controller.setSpeed(1.0)
        controller.play()
        controller.advancePlayback(by: 1.0)
        let at1x = controller.state.currentTime

        // 4x speed should advance 4x as far in the same wall-clock interval
        XCTAssertEqual(at4x, at1x * 4.0, accuracy: 0.01)
    }

    func testAdvancePlaybackReachingEndLandsOnFinalPoint() {
        controller.play()
        // Advance well past the end
        controller.advancePlayback(by: controller.state.totalDuration + 100)

        let lastRoutePoint = workout.routePoints.last!
        XCTAssertEqual(controller.state.currentTime, controller.state.totalDuration, accuracy: 0.01)
        XCTAssertEqual(controller.state.currentPointIndex, workout.routePoints.count - 1)
        XCTAssertEqual(
            controller.state.currentDistance,
            lastRoutePoint.distanceFromStartMeters,
            accuracy: 0.01
        )
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.state.playbackState, .paused)
    }

    func testAdvancePlaybackDoesNothingWhenPaused() {
        controller.play()
        controller.advancePlayback(by: 5.0)
        let afterTick = controller.state.currentTime

        controller.pause()
        controller.advancePlayback(by: 5.0)

        // Should not have advanced while paused
        XCTAssertEqual(controller.state.currentTime, afterTick)
    }

    func testAdvancePlaybackIgnoresInvalidIntervals() {
        controller.play()
        let beforeTime = controller.state.currentTime
        let beforeDistance = controller.state.currentDistance
        let beforeIndex = controller.state.currentPointIndex

        for interval in [-1.0, .nan, .infinity] {
            controller.advancePlayback(by: interval)
        }

        XCTAssertEqual(controller.state.currentTime, beforeTime)
        XCTAssertEqual(controller.state.currentDistance, beforeDistance)
        XCTAssertEqual(controller.state.currentPointIndex, beforeIndex)
    }

    func testMultipleTicksAdvanceMonotonically() {
        controller.play()
        let startTime = controller.state.currentTime
        var previousTime = startTime
        var previousIndex = controller.state.currentPointIndex

        for _ in 0..<100 {
            controller.advancePlayback(by: 1.0) // 1 second per tick
            XCTAssertGreaterThanOrEqual(controller.state.currentTime, previousTime)
            XCTAssertGreaterThanOrEqual(controller.state.currentPointIndex, previousIndex)
            previousTime = controller.state.currentTime
            previousIndex = controller.state.currentPointIndex
        }

        // After 100 ticks at 1s each we should have moved significantly
        XCTAssertGreaterThan(controller.state.currentTime, startTime)
        XCTAssertGreaterThan(controller.state.currentDistance, 0)
        XCTAssertGreaterThan(controller.state.currentPointIndex, 0)
    }
}

// MARK: - Helpers

private func createSampleWorkout() -> RunWorkout {
    let points = (0..<50).map { i -> RoutePoint in
        let fraction = Double(i) / 49.0
        return RoutePoint(
            timestamp: Date().addingTimeInterval(fraction * 1000),
            latitude: 37.7749 + fraction * 0.01,
            longitude: -122.4194 + fraction * 0.01,
            altitudeMeters: 10 + fraction * 20,
            distanceFromStartMeters: fraction * 5000,
            elapsedSeconds: fraction * 1000
        )
    }
    return RunWorkout(routePoints: points)
}

@MainActor
@Suite struct ReplayControllerCaseTests {
    /// A fresh controller with the sample workout loaded, one for each row.
    private func makeController() -> ReplayController {
        let controller = ReplayController()
        controller.load(createSampleWorkout())
        return controller
    }

    struct ProgressRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// Each progress, the fraction of the total duration it should reach, and the tolerance.
        let checks: [(progress: Double, durationFraction: Double, accuracy: Double)]
    }

    @Test(arguments: [
        ProgressRow(testDescription: "testSeekToProgress", checks: [(0.5, 0.5, 1)]),
        ProgressRow(testDescription: "testSeekToProgressClamped", checks: [
            (1.5, 1, 1), // Beyond end
            (-0.5, 0, 0), // Before start
        ]),
    ])
    func seekToProgressMapsAndClamps(_ row: ProgressRow) {
        let controller = makeController()
        for check in row.checks {
            controller.seekToProgress(check.progress)
            let expectedTime = controller.state.totalDuration * check.durationFraction
            #expect(abs(controller.state.currentTime - expectedTime) <= check.accuracy)
        }
    }

    struct SpeedRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let checks: [(speed: Double, expected: Double)]
    }

    @Test(arguments: [
        SpeedRow(testDescription: "testSetSpeed", checks: [(2.0, 2.0)]),
        SpeedRow(testDescription: "testSpeedClamping", checks: [
            (0.01, 0.1), // Below minimum
            (100, 16.0), // Above maximum
        ]),
    ])
    func setSpeedKeepsInRangeValuesAndClampsOthers(_ row: SpeedRow) {
        let controller = makeController()
        for check in row.checks {
            controller.setSpeed(check.speed)
            #expect(controller.state.playbackSpeed == check.expected)
        }
    }

    /// A non-finite input, applied after a finite one of the same kind.
    enum NonFiniteInput: Sendable, CaseIterable, CustomTestStringConvertible {
        case seekToTimeNaN
        case seekToDistanceNaN
        case seekToDistanceInfinity
        case seekToProgressNaN
        case setSpeedNaN

        var testDescription: String {
            switch self {
            case .seekToTimeNaN: "testSeekToTimeNaNIsIgnored"
            case .seekToDistanceNaN: "testSeekToDistanceNaNIsIgnored"
            case .seekToDistanceInfinity: "testSeekToDistanceInfinityIsIgnored"
            case .seekToProgressNaN: "testSeekToProgressNaNIsIgnored"
            case .setSpeedNaN: "testSetSpeedNaNIsIgnored"
            }
        }
    }

    @Test(arguments: NonFiniteInput.allCases)
    func nonFiniteSeekAndSpeedInputsAreIgnored(_ input: NonFiniteInput) {
        let controller = makeController()
        switch input {
        case .seekToTimeNaN:
            controller.seekToTime(500)
            let before = controller.state.currentTime
            controller.seekToTime(.nan)
            #expect(controller.state.currentTime == before)
        case .seekToDistanceNaN:
            controller.seekToDistance(500)
            let before = controller.state.currentDistance
            controller.seekToDistance(.nan)
            #expect(controller.state.currentDistance == before)
        case .seekToDistanceInfinity:
            controller.seekToDistance(500)
            let before = controller.state.currentDistance
            controller.seekToDistance(.infinity)
            #expect(controller.state.currentDistance == before)
        case .seekToProgressNaN:
            controller.seekToProgress(0.5)
            let before = controller.state.currentTime
            controller.seekToProgress(.nan)
            #expect(controller.state.currentTime == before)
        case .setSpeedNaN:
            controller.setSpeed(2.0)
            let before = controller.state.playbackSpeed
            controller.setSpeed(.nan)
            #expect(controller.state.playbackSpeed == before)
        }
    }
}
