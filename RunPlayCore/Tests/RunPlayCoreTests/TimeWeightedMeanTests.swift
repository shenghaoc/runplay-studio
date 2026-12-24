import Foundation
import Testing
@testable import RunPlayCore

@Suite struct TimeWeightedMeanTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// 10 minutes with a reading every 10 s, then 10 minutes with one every
    /// second, over one kilometre. The first half has a heart rate of 120 bpm,
    /// a power of 200 W, a cadence of 80 and a ground contact time of 240 ms;
    /// the second 160 bpm, 300 W, 90 and 260 ms.
    private static let readings: [(second: Double, isFirstHalf: Bool)] =
        stride(from: 0.0, through: 600, by: 10).map { ($0, true) }
        + stride(from: 601.0, through: 1_200, by: 1).map { ($0, false) }

    private static func route(heartRate: Bool = true) -> [RoutePoint] {
        readings.enumerated().map { index, reading in
            RoutePoint(
                timestamp: start.addingTimeInterval(reading.second),
                latitude: 1 + reading.second / 1_200 * 0.009,
                longitude: 1,
                distanceFromStartMeters: reading.second / 1_200 * 1_000,
                elapsedSeconds: reading.second,
                heartRateBPM: heartRate ? (reading.isFirstHalf ? 120 : 160) : nil,
                cadence: reading.isFirstHalf ? 80 : 90,
                powerWatts: reading.isFirstHalf ? 200 : 300,
                groundContactTimeMilliseconds: reading.isFirstHalf ? 240 : 260
            )
        }
    }

    private static var series: [HeartRateSample] {
        readings.map { HeartRateSample(elapsedSeconds: $0.second, heartRateBPM: $0.isFirstHalf ? 120 : 160) }
    }

    private static func analyzed(_ workout: RunWorkout) -> RunWorkout {
        var workout = workout
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }

    /// The mean of a value that is `first` for 600 s, changes over 1 s and is
    /// `second` for 599 s.
    private static func expected(_ first: Double, _ second: Double) -> Double {
        (600 * first + (first + second) / 2 + 599 * second) / 1_200
    }

    /// The plain mean of the readings would be 156.3 bpm.
    @Test func summarySplitRangeAndLapAgreeOnUnevenReadings() throws {
        let points = Self.route()
        let workout = Self.analyzed(RunWorkout(routePoints: points))
        let context = WorkoutAnalysisContext(workout: workout)
        let lap = try #require(RecordedLapAnalyzer.analyze(
            provisionalLaps: [.provisional(
                lapIndex: 1, source: .fit, trigger: .manual,
                sourceStartDate: Self.start, sourceEndDate: Self.start.addingTimeInterval(1_200),
                reportedMetrics: nil
            )],
            routePoints: points, context: context, source: .fit
        ).laps.first)
        let split = try #require(workout.splits.first)
        #expect(workout.splits.count == 1)

        let heartRate = Self.expected(120, 160)
        #expect(abs(heartRate - 140) < 0.02)
        for average in [
            workout.summary.averageHeartRateBPM, split.averageHeartRateBPM, lap.averageHeartRateBPM,
            context.timeline.averageHeartRate(from: 0, to: 1_000),
        ] {
            #expect(try abs(#require(average) - heartRate) < 1e-9)
        }
        let power = Self.expected(200, 300)
        for average in [workout.summary.averagePowerWatts, split.averagePowerWatts] {
            #expect(try abs(#require(average) - power) < 1e-9)
        }
        #expect(try abs(#require(lap.averageCadence) - Self.expected(80, 90)) < 1e-9)
        #expect(
            try abs(#require(workout.summary.averageGroundContactTimeMilliseconds) - Self.expected(240, 260)) < 1e-9
        )
        #expect(workout.summary.maxHeartRateBPM == 160)
        #expect(workout.summary.maxPowerWatts == 300)
        #expect(lap.maximumHeartRateBPM == 160)
    }

    @Test(arguments: [true, false])
    func aStandaloneSeriesIsWeightedLikeRoutePoints(withRoute: Bool) throws {
        let workout = Self.analyzed(RunWorkout(
            routePoints: withRoute ? Self.route(heartRate: false) : [],
            summary: RunSummary(totalDistanceMeters: 1_000, totalElapsedSeconds: 1_200),
            heartRateSeries: Self.series
        ))
        let expected = Self.expected(120, 160)
        #expect(try abs(#require(workout.summary.averageHeartRateBPM) - expected) < 1e-9)
        if withRoute {
            #expect(try abs(#require(workout.splits.first?.averageHeartRateBPM) - expected) < 1e-9)
        }
    }

    /// 60 s at 120 bpm, an hour without a reading, then 20 s at 160 bpm.
    @Test func aStandaloneSeriesSkipsIntervalsOverAMinute() throws {
        let workout = Self.analyzed(RunWorkout(
            summary: RunSummary(totalDistanceMeters: 10_000, totalElapsedSeconds: 3_700),
            heartRateSeries: [(0.0, 120.0), (60, 120), (3_660, 160), (3_680, 160)]
                .map { HeartRateSample(elapsedSeconds: $0.0, heartRateBPM: $0.1) }
        ))
        #expect(workout.summary.averageHeartRateBPM == 130)
    }

    /// A watch that records its position every second and its heart rate every
    /// five. Only the two readings at the start are on neighbouring points.
    @Test func readingsOnEveryFifthPointCount() throws {
        let points = (0...1_200).map { second -> RoutePoint in
            let heartRate: Double? = second < 2 ? 100 : (second.isMultiple(of: 5) ? 150 : nil)
            return RoutePoint(
                timestamp: Self.start.addingTimeInterval(Double(second)),
                latitude: 1 + Double(second) / 1_200 * 0.009,
                longitude: 1,
                distanceFromStartMeters: Double(second) / 1_200 * 1_000,
                elapsedSeconds: Double(second),
                heartRateBPM: heartRate
            )
        }
        let workout = Self.analyzed(RunWorkout(routePoints: points))
        // 1 s at 100, 4 s at 125 and 1,195 s at 150.
        let expected = 149.875
        #expect(try abs(#require(workout.summary.averageHeartRateBPM) - expected) < 1e-9)
        #expect(try abs(#require(workout.splits.first?.averageHeartRateBPM) - expected) < 1e-9)
    }

    @Test func aPauseAddsNoTimeAndAMissingReadingEndsNoInterval() {
        var mean = TimeWeightedMean()
        mean.add(100, clock: 0, elapsed: 0, segment: 0)
        let first = mean.add(100, clock: 10, elapsed: 10, segment: 0)
        #expect(first?.seconds == 10)
        // The next segment starts after a pause of 20 s.
        let acrossThePause = mean.add(150, clock: 10, elapsed: 30, segment: 1)
        #expect(acrossThePause == nil)
        mean.add(nil, clock: 20, elapsed: 40, segment: 1)
        let acrossAMissingReading = mean.add(250, clock: 40, elapsed: 60, segment: 1)
        #expect(acrossAMissingReading?.mean == 200)
        #expect(acrossAMissingReading?.seconds == 30)
        let overAMinuteLater = mean.add(300, clock: 101, elapsed: 121, segment: 1)
        #expect(overAMinuteLater == nil)
        // 10 s at 100 and 30 s at 200.
        #expect(mean.mean == 175)
    }

    @Test func withoutAnIntervalTheResultIsThePlainMean() throws {
        var mean = TimeWeightedMean()
        #expect(mean.mean == nil)
        mean.add(150, clock: 0, elapsed: 0, segment: 0)
        #expect(mean.mean == 150)
        mean.add(nil, clock: 5, elapsed: 5, segment: 0)
        mean.add(170, clock: 61, elapsed: 61, segment: 0)
        #expect(mean.mean == 160)

        // One reading alone in the summary, a split and a lap.
        var points = Self.route(heartRate: false)
        points[30].heartRateBPM = 133
        let workout = Self.analyzed(RunWorkout(routePoints: points))
        #expect(workout.summary.averageHeartRateBPM == 133)
        #expect(workout.splits.first?.averageHeartRateBPM == 133)
        let index = try RecordedLapMetricIndex(
            timeline: WorkoutTimeline(routePoints: points), cancellationCheckStride: 1_024, isCancelled: { false }
        )
        #expect(index.heartRateStatistics(in: 0..<points.count).average == 133)
        #expect(index.heartRateStatistics(in: 0..<30).average == nil)
    }

    /// Every range of the index equals a fresh pass over that range, also when
    /// the range starts or ends on a missing reading. The elapsed clock runs
    /// 30 s ahead after the pause, and there are gaps of 60 s and 61 s.
    @Test func theIndexAgreesWithAPassOverEachRange() {
        let readings: [(value: Double?, clock: Double, segment: Int)] = [
            (nil, 0, 0), (120, 0, 0), (130, 10, 0), (nil, 12, 0), (nil, 13, 0), (150, 20, 0), (155, 21, 0),
            (160, 21, 1), (170, 41, 1), (170, 41, 1), (140, 50, 1), (nil, 70, 1), (180, 110, 1),
            (nil, 150, 1), (110, 171, 1), (125, 180, 1), (nil, 190, 1),
        ]
        func elapsed(_ reading: (value: Double?, clock: Double, segment: Int)) -> Double {
            reading.clock + (reading.segment == 1 ? 30 : 0)
        }
        var index = TimeWeightedMeanIndex(capacity: readings.count)
        for reading in readings {
            index.append(reading.value, clock: reading.clock, elapsed: elapsed(reading), segment: reading.segment)
        }
        for lower in 0...readings.count {
            for upper in lower...readings.count {
                var pass = TimeWeightedMean()
                for reading in readings[lower..<upper] {
                    pass.add(reading.value, clock: reading.clock, elapsed: elapsed(reading), segment: reading.segment)
                }
                let mean = index.mean(in: lower..<upper)
                #expect((mean == nil) == (pass.mean == nil), "\(lower)..<\(upper)")
                #expect(abs((mean ?? 0) - (pass.mean ?? 0)) < 1e-9, "\(lower)..<\(upper)")
            }
        }
    }
}
