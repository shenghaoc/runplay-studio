import Foundation
import Testing
@testable import RunPlayCore

@Suite struct PlaybackEngineTests {
    @Test func testPausedWorkoutUsesElapsedDurationAndHoldsRouteState() {
        let engine = PlaybackEngine()
        engine.load(pausedWorkout())

        #expect(abs(engine.state.totalDuration - 3_300) <= 0.001)

        engine.seekToTime(1_500)
        #expect(engine.state.currentPointIndex == 1)
        #expect(abs(engine.state.currentDistance - 600) <= 0.001)
        #expect(abs((engine.selectedMetrics.elapsedSeconds ?? -1) - 1_500) <= 0.001)
        #expect(abs((engine.selectedMetrics.activeSeconds ?? -1) - 180) <= 0.001)
        #expect(engine.selectedMetrics.isInRecordingGap)

        engine.seekToTime(3_180)
        #expect(engine.state.currentPointIndex == 2)
        #expect(abs(engine.state.currentDistance - 600) <= 0.001)
        #expect(abs((engine.selectedMetrics.activeSeconds ?? -1) - 180) <= 0.001)
        #expect(!engine.selectedMetrics.isInRecordingGap)
    }

    @Test func testSteppingCrossesPauseUsingOnlyRealPoints() {
        let engine = PlaybackEngine()
        engine.load(pausedWorkout())
        engine.seekToTime(180)

        engine.stepForward()
        #expect(engine.state.currentPointIndex == 2)
        #expect(abs(engine.state.currentTime - 3_180) <= 0.001)
        #expect(abs((engine.selectedMetrics.activeSeconds ?? -1) - 180) <= 0.001)

        engine.stepBackward()
        #expect(engine.state.currentPointIndex == 1)
        #expect(abs(engine.state.currentTime - 180) <= 0.001)
    }

    @Test func testEndStateSelectsFinalPointAndStopsPlayback() {
        let engine = PlaybackEngine()
        let workout = pausedWorkout()
        engine.load(workout)
        engine.play()

        engine.advancePlayback(by: 4_000)

        #expect(!engine.isPlaying)
        #expect(abs(engine.state.currentTime - 3_300) <= 0.001)
        #expect(engine.state.currentPointIndex == workout.routePoints.count - 1)
        #expect(abs(engine.state.currentDistance - 1_000) <= 0.001)
    }

    @Test func testLoadStopAndEndRestartUseLatestPointAtDuplicateZeroTimestamp() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = RunWorkout(routePoints: [
            point(start: start, time: 0, distance: 0, segment: 0),
            point(start: start, time: 0, distance: 10, segment: 0),
            point(start: start, time: 10, distance: 100, segment: 0)
        ])
        let engine = PlaybackEngine()

        engine.load(workout)
        #expect(engine.state.currentPointIndex == 1)
        #expect(abs(engine.state.currentDistance - 10) <= 0.001)
        #expect(engine.canStepBackward)
        #expect(engine.canStepForward)

        engine.seekToTime(10)
        engine.stop()
        #expect(engine.state.currentPointIndex == 1)

        engine.seekToTime(10)
        engine.play()
        #expect(engine.state.currentPointIndex == 1)
        #expect(abs(engine.state.currentTime - 0) <= 0.001)
    }

    @Test func testDuplicateFinalTimestampKeepsForwardStepAvailableByIndex() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = RunWorkout(routePoints: [
            point(start: start, time: 0, distance: 0, segment: 0),
            point(start: start, time: 10, distance: 90, segment: 0),
            point(start: start, time: 10, distance: 100, segment: 0)
        ])
        let engine = PlaybackEngine()
        engine.load(workout)
        engine.seekToTime(10)

        #expect(!engine.canStepForward)
        engine.stepBackward()
        #expect(engine.state.currentPointIndex == 1)
        #expect(abs(engine.state.currentTime - engine.state.totalDuration) <= 0.001)
        #expect(engine.canStepForward)
    }

    @Test func testSplitAtPauseBoundaryStaysPriorUntilExactResume() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var workout = RunWorkout(routePoints: [
            point(start: start, time: 0, distance: 0, segment: 0),
            point(start: start, time: 300, distance: 1_000, segment: 0),
            point(start: start, time: 3_300, distance: 1_000, segment: 1),
            point(start: start, time: 3_600, distance: 2_000, segment: 1)
        ])
        WorkoutAnalyzer().analyze(&workout)
        let engine = PlaybackEngine()
        engine.load(workout)

        engine.seekToTime(300)
        #expect(engine.selectedMetrics.splitIndex == 0)

        engine.seekToTime(1_500)
        #expect(engine.selectedMetrics.splitIndex == 0)

        engine.seekToTime(3_300)
        #expect(engine.selectedMetrics.splitIndex == 1)
    }

    @Test func testRecordedLapOwnershipAdvancesAtSharedBoundaryAndHoldsAtFinish() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let laps = [
            recordedLap(index: 1, startTime: 0, endTime: 10, startDistance: 0, endDistance: 100),
            recordedLap(index: 2, startTime: 10, endTime: 20, startDistance: 100, endDistance: 200)
        ]
        let workout = RunWorkout(
            routePoints: [
                point(start: start, time: 0, distance: 0, segment: 0),
                point(start: start, time: 10, distance: 100, segment: 0),
                point(start: start, time: 20, distance: 200, segment: 0)
            ],
            recordedLaps: laps
        )
        let engine = PlaybackEngine()
        engine.load(workout)

        engine.seekToTime(9.999)
        #expect(engine.selectedMetrics.recordedLapIndex == 0)

        engine.seekToTime(10)
        #expect(engine.selectedMetrics.recordedLapIndex == 1)

        engine.seekToTime(20)
        #expect(engine.selectedMetrics.recordedLapIndex == 1)
    }

    @Test func testZeroDurationRecordedLapOwnsOnlyItsExactBoundary() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let laps = [
            recordedLap(index: 1, startTime: 0, endTime: 10, startDistance: 0, endDistance: 100),
            recordedLap(index: 2, startTime: 10, endTime: 10, startDistance: 100, endDistance: 100),
            recordedLap(index: 3, startTime: 10, endTime: 20, startDistance: 100, endDistance: 200)
        ]
        let workout = RunWorkout(
            routePoints: [
                point(start: start, time: 0, distance: 0, segment: 0),
                point(start: start, time: 10, distance: 100, segment: 0),
                point(start: start, time: 20, distance: 200, segment: 0)
            ],
            recordedLaps: laps
        )
        let engine = PlaybackEngine()
        engine.load(workout)

        engine.seekToTime(10)
        #expect(engine.selectedMetrics.recordedLapIndex == 1)

        engine.seekToTime(10.001)
        #expect(engine.selectedMetrics.recordedLapIndex == 2)
    }

    @Test func testEmptyAndOnePointWorkoutsRemainSafe() {
        let engine = PlaybackEngine()
        engine.load(RunWorkout(routePoints: []))
        engine.seekToTime(10)
        engine.stepForward()
        #expect(engine.currentRoutePoint == nil)

        let point = RoutePoint(
            timestamp: Date(timeIntervalSince1970: 100),
            latitude: 1,
            longitude: 1,
            distanceFromStartMeters: 0,
            elapsedSeconds: 0
        )
        engine.load(RunWorkout(routePoints: [point]))
        engine.stepForward()
        engine.stepBackward()
        #expect(engine.state.currentPointIndex == 0)
        #expect(engine.state.totalDuration == 0)
    }

    private func pausedWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            point(start: start, time: 0, distance: 0, segment: 0),
            point(start: start, time: 180, distance: 600, segment: 0),
            point(start: start, time: 3_180, distance: 600, segment: 1),
            point(start: start, time: 3_300, distance: 1_000, segment: 1)
        ]
        return RunWorkout(routePoints: points)
    }

    private func point(start: Date, time: Double, distance: Double, segment: Int) -> RoutePoint {
        RoutePoint(
            timestamp: start.addingTimeInterval(time),
            latitude: 1 + (distance / 100_000),
            longitude: 1,
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            paceSecondsPerKilometer: 300,
            routeSegmentIndex: segment
        )
    }

    private func recordedLap(
        index: Int,
        startTime: Double,
        endTime: Double,
        startDistance: Double,
        endDistance: Double
    ) -> RecordedLap {
        RecordedLap(
            lapIndex: index,
            source: .fit,
            trigger: .manual,
            startElapsedSeconds: startTime,
            endElapsedSeconds: endTime,
            startDistanceMeters: startDistance,
            endDistanceMeters: endDistance,
            elapsedSeconds: endTime - startTime,
            activeSeconds: endTime - startTime,
            movingSeconds: endTime - startTime
        )
    }
}
