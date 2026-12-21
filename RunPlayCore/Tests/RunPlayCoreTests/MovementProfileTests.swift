import Foundation
import Testing
@testable import RunPlayCore

@Suite struct MovementProfileTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Moving-only workout

    @Test func testAllMovingWorkoutProducesNoStoppedTime() throws {
        let points = (0..<10).map { i in
            point(time: Double(i) * 10, distance: Double(i) * 30, lat: 1 + Double(i) * 0.001, lon: 1)
        }
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(abs(profile.totalMovingSeconds - timeline.totalActiveSeconds) <= 0.001)
        #expect(abs(profile.totalStoppedSeconds - 0) <= 0.001)
        #expect(profile.states.filter { $0 == .moving }.count == points.count - 1)
        #expect(profile.states.filter { $0 == .stopped }.count == 0)
        // The last cumulative value is the total.
        #expect(
            abs((profile.movingSecondsByPoint.last ?? 0) - profile.totalMovingSeconds) <= 0.001
        )
    }

    // MARK: - Clear stop

    @Test func testSparseTimingUsesConservativeFallback() throws {
        var points: [RoutePoint] = []
        for i in 0..<5 {
            points.append(point(time: Double(i) * 0.25, distance: Double(i) * 3, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        let last = points.last!
        for i in 0..<10 {
            points.append(point(time: Double(5 + i) * 0.25, distance: last.distanceFromStartMeters, lat: last.latitude, lon: 1))
        }

        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(profile.diagnostics.usedConservativeFallback)
        #expect(abs(profile.totalMovingSeconds - timeline.totalActiveSeconds) <= 0.001)
        #expect(abs(profile.totalStoppedSeconds - 0) <= 0.001)
    }

    @Test func testOneSecondStationaryDwellUsesReliableTiming() throws {
        var points: [RoutePoint] = []
        for i in 0..<5 {
            points.append(point(time: Double(i), distance: Double(i) * 3, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        let last = points.last!
        for i in 0..<10 {
            points.append(point(time: Double(5 + i), distance: last.distanceFromStartMeters, lat: last.latitude, lon: 1))
        }

        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(!profile.diagnostics.usedConservativeFallback)
        #expect(profile.totalStoppedSeconds >= 4)
    }

    // MARK: - Stop and resume

    @Test func testStopFollowedByResume() throws {
        var policy = MovementDetectionPolicy.runningDefault
        policy.minimumReliableIntervalDurationSeconds = 0.5
        var points: [RoutePoint] = []
        // Moving at ~111m displacement per step
        for i in 0..<5 {
            points.append(point(time: Double(i), distance: Double(i) * 3, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        // Stopped (10s dwell at same position)
        let stoppedAt = points.last!
        for i in 0..<10 {
            points.append(point(
                time: Double(5 + i),
                distance: stoppedAt.distanceFromStartMeters,
                lat: stoppedAt.latitude,
                lon: stoppedAt.longitude
            ))
        }
        // Resume moving at ~111m displacement per step
        let resumeBase = points.last!
        let resumeLat = resumeBase.latitude
        let resumeDist = resumeBase.distanceFromStartMeters
        for i in 0..<5 {
            points.append(point(
                time: Double(15 + i),
                distance: resumeDist + Double(i + 1) * 3,
                lat: resumeLat + Double(i + 1) * 0.001,
                lon: 1
            ))
        }

        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline, policy: policy)

        #expect(profile.totalStoppedSeconds > 0)
        #expect(profile.totalMovingSeconds > 0)
        #expect(
            abs((profile.totalMovingSeconds + profile.totalStoppedSeconds) - timeline.totalActiveSeconds) <= 0.001
        )
    }

    // MARK: - Short blips (hysteresis)

    @Test func testShortBlipDoesNotTriggerFalseStop() throws {
        let policy = MovementDetectionPolicy.runningDefault
        // Single stationary point between moving points (< minimumStopDurationSeconds)
        var points: [RoutePoint] = []
        // Moving at ~111m displacement per step
        for i in 0..<5 {
            points.append(point(time: Double(i), distance: Double(i) * 3, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        // One short stationary blip (1 second at same position)
        let last = points.last!
        points.append(point(time: 5, distance: last.distanceFromStartMeters, lat: last.latitude, lon: last.longitude))
        // Resume immediately
        for i in 0..<5 {
            points.append(point(
                time: Double(6 + i),
                distance: last.distanceFromStartMeters + Double(i + 1) * 3,
                lat: last.latitude + Double(i + 1) * 0.001,
                lon: 1
            ))
        }

        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline, policy: policy)

        // Should not trigger a stop (below minimumStopDurationSeconds)
        #expect(abs(profile.totalStoppedSeconds - 0) <= 0.001)
        #expect(abs(profile.totalMovingSeconds - timeline.totalActiveSeconds) <= 0.001)
    }

    // MARK: - Pause handling

    @Test func testSegmentBoundariesArePausedNotStopped() throws {
        var points: [RoutePoint] = []
        // Segment 0: moving
        for i in 0..<5 {
            points.append(point(
                time: Double(i), distance: Double(i) * 3, lat: 1 + Double(i) * 0.001, lon: 1, segment: 0
            ))
        }
        // Segment 1 (gap): no points for 300 seconds, then resume at different location (not a stop)
        let last = points.last!
        points.append(point(
            time: 305, distance: last.distanceFromStartMeters, lat: last.latitude, lon: last.longitude, segment: 1
        ))
        for i in 1..<5 {
            points.append(point(
                time: Double(305 + i), distance: last.distanceFromStartMeters + Double(i) * 3,
                lat: last.latitude + Double(i) * 0.001, lon: 1, segment: 1
            ))
        }

        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        // Segment boundary should be .paused, not .stopped
        let pausedCount = profile.states.filter { $0 == .paused }.count
        #expect(pausedCount >= 1)
        // Active time should be much less than elapsed (gap excluded)
        #expect(timeline.totalActiveSeconds < timeline.totalElapsedSeconds)
        // Stopped time should be zero (no intra-segment stops)
        #expect(abs(profile.totalStoppedSeconds - 0) <= 0.001)
        // Moving = active = all intra-segment time
        #expect(abs(profile.totalMovingSeconds - timeline.totalActiveSeconds) <= 0.001)
    }

    // MARK: - Empty / single point

    @Test func testEmptyRouteReturnsEmptyProfile() throws {
        let timeline = WorkoutTimeline(routePoints: [])
        let profile = try MovementProfile(routePoints: [], timeline: timeline)

        #expect(profile.totalMovingSeconds == 0)
        #expect(profile.totalStoppedSeconds == 0)
        #expect(profile.states.isEmpty)
        #expect(profile.diagnostics.usedConservativeFallback)
    }

    @Test func testSinglePointReturnsEmptyProfile() throws {
        let points = [point(time: 0, distance: 0, lat: 1, lon: 1)]
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(profile.totalMovingSeconds == 0)
        #expect(profile.totalStoppedSeconds == 0)
        #expect(profile.states.isEmpty)
    }

    // MARK: - Distance range queries

    @Test func testMovingSecondsInDistanceRange() throws {
        var points: [RoutePoint] = []
        for i in 0..<10 {
            points.append(point(time: Double(i), distance: Double(i) * 10, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        let midMoving = profile.movingSeconds(from: 0, to: 50, timeline: timeline)
        #expect(midMoving != nil)
        #expect(midMoving! > 0)
        #expect(midMoving! < profile.totalMovingSeconds)
    }

    @Test func testDistanceRangeInterpolatesMovementAtSplitBoundary() throws {
        let points = (0..<3).map { index in
            point(time: Double(index) * 10, distance: Double(index) * 600, lat: 1 + Double(index) * 0.01, lon: 1)
        }
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(
            try abs(#require(profile.movingSeconds(from: 0, to: 1_000, timeline: timeline)) - (1_000.0 / 600.0 * 10)) <= 0.001
        )
    }

    @Test func testInterpolatedSampleOutsideAdjacentActiveBoundsUsesPointValue() throws {
        let points = (0..<3).map { index in
            point(
                time: Double(index) * 10,
                distance: Double(index) * 100,
                lat: 1 + Double(index) * 0.001,
                lon: 1
            )
        }
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)
        let sample = WorkoutTimeline.ElapsedSample(
            elapsedSeconds: 5,
            activeSeconds: -5,
            distanceMeters: 50,
            pointIndex: 1,
            isInterpolated: true,
            isInRecordingGap: false
        )

        #expect(
            try abs(#require(profile.movingSeconds(atElapsed: sample, timeline: timeline)) - profile.movingSecondsByPoint[1]) <= 0.001
        )
    }

    // MARK: - Diagnostics

    @Test func testDiagnosticsArePopulated() throws {
        var points: [RoutePoint] = []
        // Use 5s intervals so they fall in the reliable window (0.5-30s)
        for i in 0..<20 {
            points.append(point(time: Double(i) * 5, distance: Double(i) * 15, lat: 1 + Double(i) * 0.001, lon: 1))
        }
        let timeline = WorkoutTimeline(routePoints: points)
        let profile = try MovementProfile(routePoints: points, timeline: timeline)

        #expect(profile.diagnostics.analysedPointPairCount == points.count - 1)
        #expect(profile.diagnostics.reliableIntervalCount > 0)
    }

    // MARK: - Helpers

    private func point(
        time: Double, distance: Double, lat: Double, lon: Double, segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: start.addingTimeInterval(time),
            latitude: lat,
            longitude: lon,
            altitudeMeters: 10,
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            heartRateBPM: 120,
            routeSegmentIndex: segment
        )
    }
}
