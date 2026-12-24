import Foundation
import Testing
@testable import RunPlayCore

@Suite struct SmoothedSpeedSeriesTests {

    /// Speed over time, sampled at a fixed spacing: each point has the mean
    /// speed of the step that ends at it, as a recording device reports it.
    private func points(
        spacing: Double,
        duration: Double,
        metres: (Double) -> Double
    ) -> [RoutePoint] {
        stride(from: 0, through: duration, by: spacing).map { time in
            let before = max(0, time - spacing)
            return point(
                at: time,
                distance: metres(time),
                speed: time > 0 ? (metres(time) - metres(before)) / spacing : nil
            )
        }
    }

    private func point(
        at time: Double, distance: Double = 0, speed: Double?, segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: Date(timeIntervalSinceReferenceDate: time),
            latitude: 1,
            longitude: 103 + distance / 111_000,
            distanceFromStartMeters: distance,
            elapsedSeconds: time,
            speedMetersPerSecond: speed,
            routeSegmentIndex: segment
        )
    }

    private func series(_ points: [RoutePoint]) -> SmoothedSpeedSeries {
        SmoothedSpeedSeries(timeline: WorkoutTimeline(routePoints: points))
    }

    // MARK: - The window

    @Test func pointSpacingBarelyChangesTheSeries() throws {
        // 3 m/s, swinging by 0.6 m/s over two minutes.
        func metres(_ time: Double) -> Double {
            3 * time + 0.6 * 60 / .pi * (1 - cos(time * .pi / 60))
        }
        let fine = series(points(spacing: 1, duration: 600, metres: metres))
        let coarse = series(points(spacing: 5, duration: 600, metres: metres))

        // At a clipped end the window's edge cuts a 5 s step in two. The speed
        // changes by at most 0.0314 m/s each second, so the 2.5 s it keeps are
        // off by 0.039 m/s, which is 0.013 m/s over the 7.5 s window.
        for index in coarse.speeds.indices {
            let coarseSpeed = try #require(coarse.speeds[index])
            let fineSpeed = try #require(fine.speeds[index * 5])
            #expect(abs(coarseSpeed - fineSpeed) < 0.0135, "at \(index * 5) s")
        }
    }

    @Test func eachStepCountsForItsOverlapWithTheWindow() throws {
        // Around 20 s the window is 12.5...27.5 s: 7.5 s at 2 m/s, then 1 s at
        // 5 m/s, then 6.5 s at 4 m/s.
        let smoothed = series([
            point(at: 0, speed: 9), point(at: 20, speed: 2),
            point(at: 21, speed: 5), point(at: 40, speed: 4)
        ])
        let expected = (7.5 * 2 + 1 * 5 + 6.5 * 4) / 15
        #expect(try abs(#require(smoothed.speeds[1]) - expected) < 1e-9)
        // At the ends the window is clipped to the route.
        #expect(try abs(#require(smoothed.speeds[0]) - 2) < 1e-9)
        #expect(try abs(#require(smoothed.speeds[3]) - 4) < 1e-9)
    }

    @Test func theWindowNeverCrossesAPause() throws {
        // The pause is shorter than the window's half, so a window that
        // crossed it would mix the two speeds.
        let before = (0...30).map { point(at: Double($0), speed: 2) }
        let after = (33...60).map { point(at: Double($0), speed: 5, segment: 1) }
        let smoothed = series(before + after)

        for index in before.indices {
            #expect(try abs(#require(smoothed.speeds[index]) - 2) < 1e-9)
        }
        for index in after.indices {
            #expect(try abs(#require(smoothed.speeds[before.count + index]) - 5) < 1e-9)
        }
    }

    @Test func aStandingStretchHasNoPace() throws {
        let smoothed = series((0...120).map { time in
            point(at: Double(time), speed: (31...90).contains(time) ? 0 : 3)
        })
        #expect(try #require(smoothed.speeds[60]) < 1e-9)
        #expect(smoothed.paces[60] == nil)
        // A zero counts: with the window half in the stop, the speed is half.
        #expect(try abs(#require(smoothed.speeds[30]) - 1.5) < 1e-9)
        #expect(try abs(#require(smoothed.paces[30]) - 1_000 / 1.5) < 1e-6)
        #expect(try abs(#require(smoothed.paces[10]) - 1_000 / 3.0) < 1e-6)
    }

    @Test func aStepWithoutASpeedIsSkipped() throws {
        var route = (0...30).map { point(at: Double($0), speed: 4) }
        route[15].speedMetersPerSecond = nil
        route[16].speedMetersPerSecond = .nan
        #expect(try abs(#require(series(route).speeds[15]) - 4) < 1e-9)

        let without = series((0...30).map { point(at: Double($0), speed: nil) })
        #expect(without.speeds.allSatisfy { $0 == nil })
    }

    @Test func aSegmentWithOneTimedPointUsesItsOwnSpeed() {
        let smoothed = series([
            point(at: 0, speed: 2), point(at: 10, speed: 2),
            point(at: 60, speed: 6, segment: 1),
            point(at: 120, speed: 3, segment: 2), point(at: 130, speed: 3, segment: 2)
        ])
        #expect(smoothed.speeds[2] == 6)
        #expect(series([]).speeds.isEmpty)
    }

    // MARK: - Pace

    @Test func paceComesFromSpeed() {
        #expect(SmoothedSpeedSeries.pace(forSpeed: 4) == 250)
        #expect(SmoothedSpeedSeries.pace(forSpeed: nil) == nil)
        #expect(SmoothedSpeedSeries.pace(forSpeed: 0) == nil)
        #expect(SmoothedSpeedSeries.pace(forSpeed: .leastNonzeroMagnitude) == nil)
        #expect(SmoothedSpeedSeries.pace(forSpeed: 1_000 / 3_600.0) == nil)
    }

    // MARK: - One value everywhere

    @Test func chartReplayAndComparisonAgree() throws {
        let route = points(spacing: 5, duration: 600) { time in
            3 * time + 0.6 * 60 / .pi * (1 - cos(time * .pi / 60))
        }
        let workout = RunWorkout(routePoints: route)
        let context = WorkoutAnalysisContext(workout: workout)
        let engine = PlaybackEngine()
        engine.load(workout, analysisContext: context)
        let comparison = WorkoutComparisonService().compareMetricsOverDistance(
            primary: workout, comparison: workout,
            primaryContext: context, comparisonContext: context
        )
        #expect(comparison.count > 15)

        for sample in comparison {
            engine.seekToDistance(sample.distanceMeters)
            let replay = try #require(engine.selectedMetrics.paceSecondsPerKilometer)
            #expect(context.smoothedSpeed.pace(atDistance: sample.distanceMeters) == replay)
            #expect(sample.primaryPace == replay)
            #expect(sample.comparisonPace == replay)
        }

        // On a route point, all of them are the charted value.
        for index in [0, 7, 60, route.count - 1] {
            let charted = try #require(context.smoothedSpeed.paces[index])
            let distance = route[index].distanceFromStartMeters
            #expect(context.smoothedSpeed.pace(atDistance: distance) == charted)
            engine.seekToTime(route[index].elapsedSeconds)
            #expect(engine.selectedMetrics.paceSecondsPerKilometer == charted)
        }
    }

    /// Between two points, replay by time holds the last point's distance and
    /// value. A distance seek stops between them and interpolates. Both agree
    /// with the comparison charts, which read the speed at a distance.
    @Test func replayShowsTheSpeedAtItsDistance() throws {
        let workout = RunWorkout(routePoints: [
            point(at: 0, distance: 0, speed: 2), point(at: 20, distance: 40, speed: 2),
            point(at: 40, distance: 120, speed: 4)
        ])
        let context = WorkoutAnalysisContext(workout: workout)
        let speeds = context.smoothedSpeed.speeds
        let engine = PlaybackEngine()
        engine.load(workout, analysisContext: context)

        engine.seekToTime(30)
        let held = try #require(speeds[1])
        #expect(engine.selectedMetrics.distanceMeters == 40)
        #expect(engine.selectedMetrics.speedMetersPerSecond == held)
        #expect(engine.selectedMetrics.paceSecondsPerKilometer == 1_000 / held)
        #expect(context.smoothedSpeed.speed(atDistance: 40) == held)

        engine.seekToDistance(80)
        let interpolated = try (held + #require(speeds[2])) / 2
        let shown = try #require(engine.selectedMetrics.speedMetersPerSecond)
        #expect(engine.selectedMetrics.distanceMeters == 80)
        #expect(abs(shown - interpolated) < 1e-9)
        #expect(engine.selectedMetrics.paceSecondsPerKilometer == 1_000 / shown)
        #expect(context.smoothedSpeed.speed(atDistance: 80) == shown)
    }

    @Test func aRecordingGapHoldsTheLastValue() throws {
        let workout = RunWorkout(routePoints: [
            point(at: 0, distance: 0, speed: 2), point(at: 10, distance: 20, speed: 2),
            point(at: 60, distance: 20, speed: 5, segment: 1), point(at: 70, distance: 70, speed: 5, segment: 1)
        ])
        let engine = PlaybackEngine()
        engine.load(workout)
        engine.seekToTime(40)
        #expect(engine.selectedMetrics.isInRecordingGap)
        #expect(try abs(#require(engine.selectedMetrics.speedMetersPerSecond) - 2) < 1e-9)
    }
}
