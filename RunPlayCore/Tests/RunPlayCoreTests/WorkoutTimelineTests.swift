import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutTimelineTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func testNoPauseUsesSameElapsedAndActiveClock() {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 10, distance: 100),
            point(time: 20, distance: 200)
        ])

        #expect(abs(timeline.totalElapsedSeconds - 20) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 20) <= 0.001)
        #expect(abs(timeline.totalPausedSeconds - 0) <= 0.001)
        #expect(timeline.activeElapsedSecondsByPoint == [0, 10, 20])
    }

    @Test func testOnePauseExcludesOnlyCrossSegmentDelta() {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())

        #expect(abs(timeline.totalElapsedSeconds - 3_300) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 300) <= 0.001)
        #expect(abs(timeline.totalPausedSeconds - 3_000) <= 0.001)
        #expect(timeline.activeElapsedSecondsByPoint == [0, 180, 180, 300])
    }

    @Test func testZeroDurationSegmentBoundaryDoesNotCreatePauseTime() {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0, segment: 0),
            point(time: 10, distance: 100, segment: 0),
            point(time: 10, distance: 100, segment: 1),
            point(time: 20, distance: 200, segment: 1)
        ])

        #expect(abs(timeline.totalElapsedSeconds - 20) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 20) <= 0.001)
        #expect(abs(timeline.totalPausedSeconds - 0) <= 0.001)
    }

    @Test func testInvalidTimestampDeltaDoesNotFabricateActiveTime() {
        let invalidTimestamp = Date(timeIntervalSinceReferenceDate: .nan)
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            RoutePoint(
                timestamp: invalidTimestamp,
                latitude: 1,
                longitude: 1,
                distanceFromStartMeters: 100,
                elapsedSeconds: 10
            ),
            point(time: 20, distance: 200)
        ])

        #expect(abs(timeline.totalElapsedSeconds - 20) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 0) <= 0.001)
        #expect(abs(timeline.totalPausedSeconds - 20) <= 0.001)
        #expect(
            abs((timeline.replaySample(atElapsedTime: 10)?.activeSeconds ?? -1) - 0) <= 0.001
        )
        #expect(timeline.totalPausedSeconds.isFinite)
    }

    @Test func testDuplicateTimestampAddsNoActiveTime() {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 0, distance: 10),
            point(time: 10, distance: 100)
        ])

        #expect(abs(timeline.totalElapsedSeconds - 10) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 10) <= 0.001)
        #expect(timeline.replayPointIndex(atElapsedTime: -1) == 0)
        #expect(timeline.replaySample(atElapsedTime: -1)?.pointIndex == 0)
        #expect(timeline.replayPointIndex(atElapsedTime: 0) == 1)
    }

    @Test func testEmptyAndOnePointRoutesAreSafe() {
        let empty = WorkoutTimeline(routePoints: [])
        #expect(empty.totalElapsedSeconds == 0)
        #expect(empty.totalActiveSeconds == 0)
        #expect(empty.replaySample(atElapsedTime: 10) == nil)

        let single = WorkoutTimeline(routePoints: [point(time: 0, distance: 42)])
        #expect(single.totalElapsedSeconds == 0)
        #expect(single.totalActiveSeconds == 0)
        #expect(single.replaySample(atElapsedTime: 10)?.pointIndex == 0)
        #expect(single.distanceSample(at: 42, boundary: .rangeEnd)?.distanceMeters == 42)
    }

    @Test func testDistanceSamplingExposesBothClocksAcrossPause() throws {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())
        let sample = try #require(timeline.distanceSample(at: 800, boundary: .rangeEnd))

        #expect(abs(sample.elapsedSeconds - 3_240) <= 0.001)
        #expect(abs(sample.activeSeconds - 240) <= 0.001)

        let range = try #require(timeline.distanceRange(from: 0, to: 1_000))
        #expect(abs(range.elapsedSeconds - 3_300) <= 0.001)
        #expect(abs(range.activeSeconds - 300) <= 0.001)
        #expect(abs(range.pausedSeconds - 3_000) <= 0.001)
    }

    @Test func testElevationInterpolationPreservesBelowSeaLevelAltitudes() {
        let timeline = WorkoutTimeline(routePoints: [
            RoutePoint(
                timestamp: start,
                latitude: 1,
                longitude: 1,
                altitudeMeters: -30,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(300),
                latitude: 1.01,
                longitude: 1,
                altitudeMeters: -10,
                distanceFromStartMeters: 1_000,
                elapsedSeconds: 300
            )
        ])

        #expect(
            abs((timeline.signedElevationChange(from: 250, to: 750) ?? -1) - 10) <= 0.001
        )
        #expect(
            abs((timeline.elevationGain(from: 250, to: 750) ?? -1) - 10) <= 0.001
        )
    }

    @Test func testDuplicateDistanceBoundaryUsesStopForEndAndResumeForStart() throws {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())
        let end = try #require(timeline.distanceSample(at: 600, boundary: .rangeEnd))
        let start = try #require(timeline.distanceSample(at: 600, boundary: .rangeStart))

        #expect(end.pointIndex == 1)
        #expect(abs(end.elapsedSeconds - 180) <= 0.001)
        #expect(start.pointIndex == 2)
        #expect(abs(start.elapsedSeconds - 3_180) <= 0.001)
        #expect(abs(end.activeSeconds - start.activeSeconds) <= 0.001)
    }

    @Test func testSameSegmentDistancePlateauIsNotDoubleCountedAcrossRanges() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 300, distance: 1_000),
            point(time: 400, distance: 1_000),
            point(time: 700, distance: 2_000)
        ])

        let first = try #require(timeline.distanceRange(from: 0, to: 1_000))
        let second = try #require(timeline.distanceRange(from: 1_000, to: 2_000))

        #expect(abs(first.activeSeconds - 300) <= 0.001)
        #expect(abs(second.activeSeconds - 400) <= 0.001)
        #expect(abs((first.activeSeconds + second.activeSeconds) - timeline.totalActiveSeconds) <= 0.001)
        #expect(abs((first.elapsedSeconds + second.elapsedSeconds) - timeline.totalElapsedSeconds) <= 0.001)
    }

    @Test func testTerminalSameSegmentDistancePlateauUsesFinalTimerSample() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 300, distance: 1_000),
            point(time: 400, distance: 1_000)
        ])

        let sample = try #require(timeline.distanceSample(at: 1_000, boundary: .rangeEnd))
        let range = try #require(timeline.distanceRange(from: 0, to: 1_000))

        #expect(sample.pointIndex == 2)
        #expect(abs(sample.elapsedSeconds - timeline.totalElapsedSeconds) <= 0.001)
        #expect(abs(sample.activeSeconds - timeline.totalActiveSeconds) <= 0.001)
        #expect(abs(range.elapsedSeconds - 400) <= 0.001)
        #expect(abs(range.activeSeconds - 400) <= 0.001)
    }

    @Test func testFallsBackToSuppliedElapsedWhenTimestampsDoNotSpan() {
        // Simulate a route whose timestamps are all equal but whose
        // RoutePoint.elapsedSeconds carries valid values — the scenario
        // RoutePointSanitizer already handles for imported/legacy data.
        let commonDate = Date(timeIntervalSince1970: 1_700_000_000)
        let timeline = WorkoutTimeline(routePoints: [
            RoutePoint(
                timestamp: commonDate,
                latitude: 1,
                longitude: 1,
                altitudeMeters: 10,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: commonDate,
                latitude: 1.01,
                longitude: 1,
                altitudeMeters: 15,
                distanceFromStartMeters: 500,
                elapsedSeconds: 180,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: commonDate,
                latitude: 1.02,
                longitude: 1,
                altitudeMeters: 20,
                distanceFromStartMeters: 1_000,
                elapsedSeconds: 300,
                routeSegmentIndex: 0
            )
        ])

        #expect(abs(timeline.totalElapsedSeconds - 300) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 300) <= 0.001)
        #expect(abs(timeline.totalPausedSeconds - 0) <= 0.001)
        #expect(
            abs((timeline.elapsedSeconds(atPointIndex: 2) ?? -1) - 300) <= 0.001
        )

        let sample = timeline.distanceSample(at: 500, boundary: .rangeEnd)
        #expect(abs((sample?.elapsedSeconds ?? -1) - 180) <= 0.001)
        #expect(abs((sample?.activeSeconds ?? -1) - 180) <= 0.001)

        let range = timeline.distanceRange(from: 0, to: 1_000)
        #expect(abs((range?.elapsedSeconds ?? -1) - 300) <= 0.001)
        #expect(abs((range?.activeSeconds ?? -1) - 300) <= 0.001)
    }

    @Test func testSuppliedElapsedFallbackRejectsRegressingElapsedValues() {
        let commonDate = Date(timeIntervalSince1970: 1_700_000_000)
        let timeline = WorkoutTimeline(routePoints: [
            RoutePoint(
                timestamp: commonDate,
                latitude: 1,
                longitude: 1,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: commonDate,
                latitude: 1.01,
                longitude: 1,
                distanceFromStartMeters: 500,
                elapsedSeconds: 180
            ),
            RoutePoint(
                timestamp: commonDate,
                latitude: 1.02,
                longitude: 1,
                distanceFromStartMeters: 1_000,
                elapsedSeconds: 120
            )
        ])

        // The last point sets elapsedTotal = 120, so the regressing middle
        // value (180) is clamped to the total and the final total is 120.
        #expect(abs(timeline.totalElapsedSeconds - 120) <= 0.001)
        #expect(abs(timeline.totalActiveSeconds - 120) <= 0.001)
        #expect(
            abs((timeline.elapsedSeconds(atPointIndex: 2) ?? -1) - 120) <= 0.001
        )
    }

    @Test func testReplayHoldsDuringGapAndJumpsAtExactResumeTime() throws {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())
        let duringPause = try #require(timeline.replaySample(atElapsedTime: 1_500))

        #expect(duringPause.pointIndex == 1)
        #expect(abs(duringPause.distanceMeters - 600) <= 0.001)
        #expect(abs(duringPause.elapsedSeconds - 1_500) <= 0.001)
        #expect(abs(duringPause.activeSeconds - 180) <= 0.001)
        #expect(duringPause.isInRecordingGap)

        let resume = try #require(timeline.replaySample(atElapsedTime: 3_180))
        #expect(resume.pointIndex == 2)
        #expect(abs(resume.activeSeconds - 180) <= 0.001)
        #expect(!resume.isInRecordingGap)
    }

    // MARK: - Elapsed-time boundary sampling

    @Test func testElapsedSampleExactlyOnPoint() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 10, distance: 100),
            point(time: 20, distance: 200)
        ])
        let sample = try #require(timeline.elapsedSample(at: 10, boundary: .rangeStart))
        #expect(abs(sample.elapsedSeconds - 10) <= 0.001)
        #expect(abs(sample.distanceMeters - 100) <= 0.001)
        #expect(!sample.isInterpolated)
    }

    @Test func testElapsedSampleBetweenPointsInterpolates() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 10, distance: 100),
            point(time: 20, distance: 200)
        ])
        let sample = try #require(timeline.elapsedSample(at: 15, boundary: .rangeEnd))
        #expect(abs(sample.elapsedSeconds - 15) <= 0.001)
        #expect(abs(sample.distanceMeters - 150) <= 0.001)
        #expect(sample.isInterpolated)
        #expect(abs(sample.activeSeconds - 15) <= 0.001)
    }

    @Test func testExactDuplicateElapsedRangeEndUsesLastSameSegmentPoint() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 10, distance: 100),
            point(time: 10, distance: 120),
            point(time: 20, distance: 200)
        ])

        let start = try #require(timeline.elapsedSample(at: 10, boundary: .rangeStart))
        let end = try #require(timeline.elapsedSample(at: 10, boundary: .rangeEnd))
        #expect(start.pointIndex == 1)
        #expect(end.pointIndex == 2)
        #expect(abs(end.distanceMeters - 120) <= 0.001)
    }

    @Test func testElapsedSampleInsideRecordingGap() throws {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())
        let startSide = try #require(timeline.elapsedSample(at: 1_500, boundary: .rangeStart))
        let endSide = try #require(timeline.elapsedSample(at: 1_500, boundary: .rangeEnd))
        #expect(startSide.isInRecordingGap)
        #expect(endSide.isInRecordingGap)
        // Range end holds pre-pause distance; range start resumes after gap.
        #expect(abs(endSide.distanceMeters - 600) <= 0.001)
        #expect(abs(startSide.distanceMeters - 600) <= 0.001)
        #expect(endSide.pointIndex == 1)
        #expect(startSide.pointIndex == 2)
    }

    @Test func testElapsedSampleBeforeStartAndAfterEndClamps() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 20, distance: 200)
        ])
        let before = try #require(timeline.elapsedSample(at: -5, boundary: .rangeStart))
        let after = try #require(timeline.elapsedSample(at: 100, boundary: .rangeEnd))
        #expect(abs(before.elapsedSeconds - 0) <= 0.001)
        #expect(abs(after.elapsedSeconds - 20) <= 0.001)
    }

    @Test func testTimeRangeAcrossPause() throws {
        let timeline = WorkoutTimeline(routePoints: pausedRoute())
        let range = try #require(timeline.timeRange(from: 0, to: 3_300))
        #expect(abs(range.elapsedSeconds - 3_300) <= 0.001)
        #expect(abs(range.activeSeconds - 300) <= 0.001)
        #expect(abs(range.pausedSeconds - 3_000) <= 0.001)
    }

    @Test func testZeroDurationTimeRange() throws {
        let timeline = WorkoutTimeline(routePoints: [
            point(time: 0, distance: 0),
            point(time: 10, distance: 100)
        ])
        let range = try #require(timeline.timeRange(from: 5, to: 5))
        #expect(abs(range.elapsedSeconds - 0) <= 0.001)
        #expect(abs(range.activeSeconds - 0) <= 0.001)
    }

    private func pausedRoute() -> [RoutePoint] {
        [
            point(time: 0, distance: 0, segment: 0),
            point(time: 180, distance: 600, segment: 0),
            point(time: 3_180, distance: 600, segment: 1),
            point(time: 3_300, distance: 1_000, segment: 1)
        ]
    }

    private func point(time: Double, distance: Double, segment: Int = 0) -> RoutePoint {
        RoutePoint(
            timestamp: start.addingTimeInterval(time),
            latitude: 1 + (distance / 100_000),
            longitude: 1,
            altitudeMeters: 10 + (distance / 100),
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            heartRateBPM: 120 + (distance / 100),
            routeSegmentIndex: segment
        )
    }
}
