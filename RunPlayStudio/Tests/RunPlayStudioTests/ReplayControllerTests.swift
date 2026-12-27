import Foundation
import Testing
import RunPlayCore
@testable import RunPlayStudio

@Suite final class ReplayControllerTests {

    var controller: ReplayController!
    var workout: RunWorkout!

    init() {
        controller = ReplayController()
        workout = createSampleWorkout()
        controller.load(workout)
    }

    @Test func testInitialState() {
        #expect(controller.state.playbackState == .stopped)
        #expect(controller.state.currentTime == 0)
        #expect(controller.state.currentDistance == 0)
        #expect(controller.state.currentPointIndex == 0)
        #expect(controller.state.playbackSpeed == 1.0)
        #expect(controller.state.totalDuration > 0)
        #expect(controller.state.totalDistance > 0)
        #expect(controller.hasPlayableTimeline)
        #expect(controller.currentRoutePoint != nil)
        #expect(controller.currentRoutePoint?.id == workout.routePoints[0].id)
    }

    @Test func testWorkoutWithoutRouteHasNoPlayableTimeline() {
        controller.load(
            RunWorkout(
                routePoints: [],
                summary: RunSummary(totalElapsedSeconds: 600)
            )
        )

        #expect(!controller.hasPlayableTimeline)
        #expect(!controller.isPlaying)
    }

    @Test func testLoadStopsActivePlaybackTimer() {
        controller.play()
        #expect(controller.hasActiveTimer)

        controller.load(createSampleWorkout())

        #expect(!controller.hasActiveTimer)
        #expect(!controller.isPlaying)
        #expect(controller.state.playbackState == .stopped)
    }

    /// The timer stops while a slider is dragged, and the next tick is late.
    @Test func testALateTickDoesNotJumpPastTheChosenPosition() {
        controller.play()
        controller.seekToTime(10)
        controller.tick(at: .now + .seconds(5))
        #expect(controller.state.currentTime == 10.25)
        controller.stop()
    }

    /// A tick measured from before the change would move the position.
    @Test func testATickAfterASeekAddsNoTimeFromBeforeIt() {
        controller.play()
        let seekTime = SuspendingClock.now
        controller.tick(at: seekTime - .seconds(5))
        controller.seekToTime(10)
        controller.tick(at: seekTime)
        #expect(controller.state.currentTime == 10)
        controller.stop()
    }

    @Test func testATickAfterASpeedChangeAddsNoTimeFromBeforeIt() {
        let changes: [(ReplayController) -> Void] = [
            { $0.setSpeed(8) }, { _ = $0.faster() }, { _ = $0.slower() },
        ]
        for change in changes {
            controller.play()
            controller.seekToTime(10)
            let changeTime = SuspendingClock.now
            controller.tick(at: changeTime - .seconds(5))
            change(controller)
            controller.tick(at: changeTime)
            #expect(controller.state.currentTime == 10)
        }
        controller.stop()
    }

    @Test func testSeekingRefreshesAReaderOfOnlyTheSelectedMetrics() async {
        var distances: [Double?] = []
        let recorder = ObservationRecorder()
        recorder.start(
            read: { [controller] in _ = controller!.selectedMetrics },
            onChange: { [controller] in distances.append(controller!.selectedMetrics.distanceMeters) }
        )
        defer { recorder.cancel() }

        controller.seekToTime(controller.state.totalDuration / 2)
        for _ in 0..<100 where distances.isEmpty { await Task.yield() }

        #expect(distances == [controller.selectedMetrics.distanceMeters])
        #expect(controller.selectedMetrics.distanceMeters != 0)
    }

    @Test func testSeekToDistance() {
        let halfDist = controller.state.totalDistance / 2
        controller.seekToDistance(halfDist)

        #expect(abs(controller.state.currentDistance - halfDist) <= 10)
    }

    @Test func testPlayPauseToggle() {
        #expect(!controller.isPlaying)

        controller.togglePlayPause()
        #expect(controller.isPlaying)
        #expect(controller.state.playbackState == .playing)

        controller.togglePlayPause()
        #expect(!controller.isPlaying)
        #expect(controller.state.playbackState == .paused)
    }

    @Test func testSeekBySecondsClamps() {
        controller.seekBySeconds(5)
        #expect(abs(controller.state.currentTime - 5) <= 1)

        controller.seekBySeconds(-100_000)
        #expect(abs(controller.state.currentTime - 0) <= 0.01)

        controller.seekBySeconds(controller.state.totalDuration + 100)
        #expect(abs(controller.state.currentTime - controller.state.totalDuration) <= 1)
    }

    @Test func testSlowerAndFasterUseSupportedOptions() {
        controller.setSpeed(1.0)
        #expect(controller.faster() == 2.0)
        #expect(controller.faster() == 4.0)
        #expect(controller.slower() == 2.0)
        controller.setSpeed(0.25)
        #expect(controller.slower() == 0.25)
        controller.setSpeed(8.0)
        #expect(controller.faster() == 8.0)
    }

    @Test func testRestartResetsAndPauses() {
        controller.play()
        controller.seekToTime(controller.state.totalDuration / 2)
        controller.restart()
        #expect(!controller.isPlaying)
        #expect(abs(controller.state.currentTime - 0) <= 0.01)
        #expect(controller.state.currentDistance == 0)
        #expect(controller.state.currentPointIndex == 0)
        #expect(controller.state.playbackState == .stopped)
    }

    @Test func testStepForward() {
        let initialIndex = controller.state.currentPointIndex
        controller.stepForward()
        #expect(controller.state.currentPointIndex == initialIndex + 1)
        #expect(controller.currentRoutePoint?.id == workout.routePoints[initialIndex + 1].id)
    }

    @Test func testStepBackward() {
        controller.seekToTime(controller.state.totalDuration / 2)
        let midIndex = controller.state.currentPointIndex
        #expect(midIndex > 0)
        controller.stepBackward()
        #expect(controller.state.currentPointIndex == midIndex - 1)
    }

    /// Follow Runner tells a seek from playback by this count.
    @Test func testOnlySeeksRaiseTheSeekCount() {
        controller.play()
        controller.advancePlayback(by: 1)
        controller.pause()
        controller.setSpeed(2)
        #expect(controller.seekCount == 0)

        controller.seekToTime(10)
        controller.seekToProgress(0.5)
        controller.seekToDistance(100)
        controller.seekBySeconds(5)
        controller.stepForward()
        controller.stepBackward()
        controller.stop()
        #expect(controller.seekCount == 7)
    }

    @Test func testSelectedMetricsAfterSeek() {
        controller.seekToTime(500)
        let metrics = controller.selectedMetrics
        #expect(metrics.elapsedSeconds != nil)
        #expect(abs(metrics.elapsedSeconds! - 500) <= 30)
        #expect(metrics.distanceMeters != nil)
        #expect(metrics.distanceMeters! > 0)
        #expect(metrics.distanceMeters!.isFinite)
        // Formatted as MM:SS, with the distance and pace units.
        #expect(metrics.formattedElapsed.contains(":"))
        #expect(metrics.formattedDistance.contains("km"))
        #expect(metrics.formattedPace.contains("/km"))
    }

    @Test func testSelectedMetricsHandlesMissingData() {
        let noHRWorkout = createSampleWorkout()
        controller.load(noHRWorkout)
        controller.seekToTime(500)

        let metrics = controller.selectedMetrics
        #expect(metrics.heartRateBPM == nil)
    }

    @Test func testRepeatedTimestampsDoNotCrash() {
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
        #expect(controller.currentRoutePoint != nil)
        #expect(controller.selectedMetrics.elapsedSeconds == 0)
    }

    @Test func testShortRouteDoesNotCrash() {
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
        #expect(controller.state.currentPointIndex == 1)
        #expect(controller.selectedMetrics.distanceMeters == 100)
    }

    // MARK: - Playback Tick (advancePlayback)

    @Test func testAdvancePlaybackRespectsSpeedMultiplier() {
        controller.setSpeed(4.0)
        controller.play()

        controller.advancePlayback(by: 1.0) // 1 second wall-clock
        let at4x = controller.state.currentTime

        controller.stop()
        controller.setSpeed(1.0)
        controller.play()
        controller.advancePlayback(by: 1.0)
        let at1x = controller.state.currentTime

        #expect(abs(at4x - (at1x * 4.0)) <= 0.01)
    }

    @Test func testAdvancePlaybackReachingEndLandsOnFinalPoint() {
        controller.play()
        controller.advancePlayback(by: controller.state.totalDuration + 100)

        let lastRoutePoint = workout.routePoints.last!
        #expect(abs(controller.state.currentTime - controller.state.totalDuration) <= 0.01)
        #expect(controller.state.currentPointIndex == workout.routePoints.count - 1)
        #expect(
            abs(controller.state.currentDistance - lastRoutePoint.distanceFromStartMeters) <= 0.01
        )
        #expect(!controller.isPlaying)
        #expect(controller.state.playbackState == .paused)
    }

    @Test func testAdvancePlaybackDoesNothingWhenPaused() {
        controller.play()
        controller.advancePlayback(by: 5.0)
        let afterTick = controller.state.currentTime

        controller.pause()
        controller.advancePlayback(by: 5.0)

        #expect(controller.state.currentTime == afterTick)
    }

    @Test func testAdvancePlaybackIgnoresInvalidIntervals() {
        controller.play()
        let beforeTime = controller.state.currentTime
        let beforeDistance = controller.state.currentDistance
        let beforeIndex = controller.state.currentPointIndex

        for interval in [-1.0, .nan, .infinity] {
            controller.advancePlayback(by: interval)
        }

        #expect(controller.state.currentTime == beforeTime)
        #expect(controller.state.currentDistance == beforeDistance)
        #expect(controller.state.currentPointIndex == beforeIndex)
    }

    @Test func testMultipleTicksAdvanceMonotonically() {
        controller.play()
        let startTime = controller.state.currentTime
        var previousTime = startTime
        var previousIndex = controller.state.currentPointIndex

        for _ in 0..<100 {
            controller.advancePlayback(by: 1.0) // 1 second per tick
            #expect(controller.state.currentTime >= previousTime)
            #expect(controller.state.currentPointIndex >= previousIndex)
            previousTime = controller.state.currentTime
            previousIndex = controller.state.currentPointIndex
        }

        #expect(controller.state.currentTime > startTime)
        #expect(controller.state.currentDistance > 0)
        #expect(controller.state.currentPointIndex > 0)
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
