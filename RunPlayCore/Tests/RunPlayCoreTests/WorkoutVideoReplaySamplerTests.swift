import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutVideoReplaySamplerTests {
    @Test func testContinuousRunSamplesFinalPoint() throws {
        let workout = continuousWorkout()
        let sampler = WorkoutVideoReplaySampler(workout: workout)
        let plan = try WorkoutVideoFramePlan(
            frameCount: 20,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: sampler.totalElapsedSeconds
        )
        let first = sampler.sample(frameIndex: 0, plan: plan)
        let last = sampler.sample(frameIndex: plan.frameCount - 1, plan: plan)

        #expect(abs(first.sourceElapsedSeconds - 0) <= 1e-9)
        #expect(abs(first.progress - 0) <= 1e-12)
        #expect(abs(last.progress - 1) <= 1e-12)
        #expect(
            abs(last.sourceElapsedSeconds - plan.sourceTotalElapsedSeconds) <= 1e-9
        )
        #expect(last.routePointIndex == workout.routePoints.count - 1)
        #expect(last.distanceMeters > first.distanceMeters)
        #expect(last.heartRateBPM != nil)
        #expect(last.correctedElevationMeters != nil)
    }

    @Test func testRecordingGapAndPauseSemantics() throws {
        let workout = gapWorkout()
        let sampler = WorkoutVideoReplaySampler(workout: workout)
        #expect(sampler.hasPlayableTimeline)
        let plan = try WorkoutVideoFramePlan(
            frameCount: 11,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: sampler.totalElapsedSeconds
        )

        // Midpoint should land in or near the gap depending on timeline.
        var sawGap = false
        for index in 0..<plan.frameCount {
            let sample = sampler.sample(frameIndex: index, plan: plan)
            if sample.isInRecordingGap || sample.movementState == .paused {
                sawGap = true
            }
        }
        #expect(sawGap)
    }

    /// At one point per second a runner covers about 3 m between points. That
    /// is too short to be sure of movement, but it counts as moving time.
    @Test(arguments: [(at: 30.0, panel: "Moving", video: "Running"), (90, "Stopped", "Stopped")])
    func testAOnePointPerSecondRunIsLabelledLikeItsClock(at seconds: Double, panel: String, video: String) throws {
        let workout = oneSecondWorkoutWithAStop()
        let engine = PlaybackEngine()
        engine.load(workout)
        engine.seekToTime(seconds)
        #expect(engine.selectedMetrics.movementState == (panel == "Moving" ? .uncertain : .stopped))
        #expect(engine.selectedMetrics.movementStateLabel == panel)

        // One frame per second of the run.
        let sampler = WorkoutVideoReplaySampler(workout: workout)
        let plan = try WorkoutVideoFramePlan(
            frameCount: 121,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: sampler.totalElapsedSeconds
        )
        let sample = sampler.sample(frameIndex: Int(seconds), plan: plan)
        #expect(sample.sourceElapsedSeconds == seconds)
        #expect(sample.stateLabel == video)
    }

    @Test func testNoMovementStateHasNoLabel() {
        #expect(SelectedMetrics().movementStateLabel == "---")
    }

    @Test func testMissingMetricsRemainNilNotZero() throws {
        let workout = metricsSparseWorkout()
        let sampler = WorkoutVideoReplaySampler(workout: workout)
        let plan = try WorkoutVideoFramePlan(
            frameCount: 10,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: max(sampler.totalElapsedSeconds, 1)
        )
        let sample = sampler.sample(frameIndex: 5, plan: plan)
        #expect(sample.heartRateBPM == nil)
        // Elevation may be nil or present from altitude; HR must stay nil.
    }

    @Test func testPrivateSamplerDoesNotRequireLiveController() throws {
        let workout = continuousWorkout()
        let live = PlaybackEngine()
        live.load(workout)
        live.seekToTime(40)
        live.setSpeed(4)
        let liveSnapshot = live.state

        let sampler = WorkoutVideoReplaySampler(workout: workout)
        let plan = try WorkoutVideoFramePlan(
            frameCount: 20,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: sampler.totalElapsedSeconds
        )
        _ = sampler.sample(frameIndex: 19, plan: plan)

        #expect(abs(live.state.currentTime - liveSnapshot.currentTime) <= 1e-9)
        #expect(abs(live.state.playbackSpeed - liveSnapshot.playbackSpeed) <= 1e-9)
        #expect(live.state.currentPointIndex == liveSnapshot.currentPointIndex)
    }

    @Test func testEligibilityGates() {
        #expect(WorkoutVideoExportEligibility.canExportVideo(continuousWorkout()))
        #expect(!WorkoutVideoExportEligibility.canExportVideo(RunWorkout(routePoints: [])))
        #expect(WorkoutVideoExportEligibility.unavailableHelp(for: RunWorkout(routePoints: [])) != nil)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let onePointWithSummary = RunWorkout(
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 37.77,
                    longitude: -122.42,
                    elapsedSeconds: 0
                ),
            ],
            summary: RunSummary(totalElapsedSeconds: 60)
        )
        #expect(!WorkoutVideoExportEligibility.hasPlayableTimeline(onePointWithSummary))

        let timestampPlayable = RunWorkout(
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 37.77,
                    longitude: -122.42,
                    elapsedSeconds: 0
                ),
                RoutePoint(
                    timestamp: start.addingTimeInterval(30),
                    latitude: 37.78,
                    longitude: -122.41,
                    elapsedSeconds: 0
                ),
            ],
            summary: RunSummary(totalElapsedSeconds: 0)
        )
        #expect(WorkoutVideoExportEligibility.hasPlayableTimeline(timestampPlayable))
    }

    @Test func testVideoFilename() {
        let workout = continuousWorkout()
        let name = ExportFilenameBuilder.videoReplayFilename(for: workout)
        #expect(name.hasSuffix("-replay.mp4"))
        #expect(!name.contains(" "))
    }

    // MARK: - Fixtures

    private func continuousWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<40 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 5),
                    latitude: 37.77 + index * 0.0001,
                    longitude: -122.42 + index * 0.00008,
                    altitudeMeters: 20 + index * 0.2,
                    distanceFromStartMeters: index * 12,
                    elapsedSeconds: index * 5,
                    paceSecondsPerKilometer: 300,
                    heartRateBPM: 140 + Double(i % 10)
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Video Sampler", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: 468,
                totalElapsedSeconds: 195,
                averagePaceSecondsPerKilometer: 300,
                elevationGainMeters: 8,
                averageHeartRateBPM: 145
            )
        )
    }

    /// 60 s at 3 m/s, then 60 s standing still, with a point every second.
    private func oneSecondWorkoutWithAStop() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = (0...120).map { second in
            let distance = Double(min(second, 60)) * 3
            return RoutePoint(
                timestamp: start.addingTimeInterval(Double(second)),
                latitude: 37.77 + distance / 111_000,
                longitude: -122.42,
                distanceFromStartMeters: distance,
                elapsedSeconds: Double(second)
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "One Second", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 180, totalElapsedSeconds: 120)
        )
    }

    private func gapWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<10 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(i) * 3),
                latitude: 37.77 + Double(i) * 0.0001,
                longitude: -122.42,
                distanceFromStartMeters: Double(i) * 10,
                elapsedSeconds: Double(i) * 3,
                routeSegmentIndex: 0
            ))
        }
        // Recording gap: segment 1 resumes after a jump in elapsed time.
        for i in 0..<10 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(40 + i) * 3),
                latitude: 37.78 + Double(i) * 0.0001,
                longitude: -122.41,
                distanceFromStartMeters: 100 + Double(i) * 10,
                elapsedSeconds: Double(40 + i) * 3,
                routeSegmentIndex: 1
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Gap Run", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 190, totalElapsedSeconds: 147)
        )
    }

    private func metricsSparseWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<15 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 4),
                    latitude: 37.77 + index * 0.0001,
                    longitude: -122.42,
                    distanceFromStartMeters: index * 10,
                    elapsedSeconds: index * 4
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Sparse", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 140, totalElapsedSeconds: 56)
        )
    }
}
