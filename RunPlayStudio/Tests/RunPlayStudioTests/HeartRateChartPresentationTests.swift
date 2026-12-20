import Accessibility
import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Workouts for the heart-rate display tests, built the way an Apple Health
/// export run is: its heart rate is a standalone series, because the route GPX
/// files hold none, and a run without a route reports only totals.
enum HeartRateDisplayFixtures {
    static let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// Route points 30 s and 100 m apart. `heartRate` supplies each point's own
    /// reading, as a FIT or TCX route does; none by default.
    static func routePoints(count: Int, heartRate: ((Int) -> Double?)? = nil) -> [RoutePoint] {
        (0..<count).map { (index: Int) -> RoutePoint in
            let step = Double(index)
            return RoutePoint(
                timestamp: start.addingTimeInterval(step * 30),
                latitude: 1.3 + step * 0.001,
                longitude: 103.8 + step * 0.001,
                distanceFromStartMeters: step * 100,
                elapsedSeconds: step * 30,
                heartRateBPM: heartRate?(index)
            )
        }
    }

    static func series(_ readings: [(seconds: Double, bpm: Double?)], segment: Int = 0) -> [HeartRateSample] {
        readings.map {
            HeartRateSample(elapsedSeconds: $0.seconds, heartRateBPM: $0.bpm, segmentIndex: segment)
        }
    }

    /// An analyzed workout. A workout with no route points is seeded with the
    /// totals its source reported, which is all a route-less run has.
    static func workout(
        source: WorkoutSource = .healthKit,
        routePoints: [RoutePoint] = [],
        series: [HeartRateSample]? = nil
    ) -> RunWorkout {
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Fixture", startDate: start),
            source: source,
            routePoints: routePoints,
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500),
            heartRateSeries: series
        )
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }
}

/// Heart rate on the workout detail: where it is charted from, and what the
/// chart says. A Health export run keeps its heart rate in a standalone series,
/// so the chart reads it through the workout's single accessor, not from route
/// points.
@MainActor
@Suite struct HeartRateChartPresentationTests {
    private typealias Fixtures = HeartRateDisplayFixtures

    // MARK: - Which plan a workout gets

    @Test func testRouteLessRunWithASeriesIsChartedOverTime() {
        let workout = Fixtures.workout(series: Fixtures.series([(0, 120), (60, 130), (120, 140)]))

        guard case .timeDomain(let points) = HeartRateChartPlan.plan(for: workout) else {
            Issue.record("a route-less run with readings charts them over time")
            return
        }
        #expect(points.map(\.minutes) == [0, 1, 2])
        #expect(points.map(\.bpm) == [120, 130, 140])
        #expect(Set(points.map(\.seriesID)).count == 1)
    }

    @Test func testRoutedRunWithRoutePointHeartRateKeepsTheDistanceChart() {
        let workout = Fixtures.workout(
            source: .fit,
            routePoints: Fixtures.routePoints(count: 4) { 150 + Double($0) }
        )

        #expect(HeartRateChartPlan.plan(for: workout) == .routePoints)
    }

    @Test func testRoutedRunWhoseHeartRateIsOnlyASeriesIsAlignedByTimestamp() {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 4),
            series: Fixtures.series([(0, 120), (60, 130)])
        )

        // The route points sit at 0, 30, 60 and 90 s; each takes the reading
        // that applies at its own time, held until the next one arrives.
        guard case .alignedToRoute(let values, let readings) = HeartRateChartPlan.plan(for: workout) else {
            Issue.record("a series on a routed run is aligned to the route")
            return
        }
        #expect(values == [120, 120, 130, 130])
        #expect(readings == [120, 130])
    }

    @Test func testRoutePointsBeforeTheFirstReadingHaveNoValue() {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 4),
            series: Fixtures.series([(45, 120), (75, 130)])
        )

        #expect(
            HeartRateChartPlan.plan(for: workout).heldValuesByRoutePoint == [nil, nil, 120, 130],
            "a reading is never invented before the source reported one"
        )
    }

    /// Scrubbing the distance chart shows the reading replay shows at the same
    /// distance: between two route points that is the earlier point's, not the
    /// next one's.
    @Test func testHeldReadingAtADistanceIsTheOneReplayShows() {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 6),
            series: Fixtures.series([(0, 118), (50, 126), (95, 137), (140, 149)])
        )
        let plan = HeartRateChartPlan.plan(for: workout)
        let replay = PlaybackEngine()
        replay.load(workout)
        let timeline = WorkoutAnalysisContext(workout: workout).timeline
        let total = workout.routePoints.last?.distanceFromStartMeters ?? 0
        let distances: [(label: String, metres: Double)] = [
            ("before the start", -50),
            ("at the first route point", 0),
            ("between two route points", 150),
            ("at a route point", 200),
            ("at the last route point", total),
            ("beyond the end", total + 50),
        ]

        for (label, distance) in distances {
            replay.seekToDistance(distance)
            #expect(
                plan.heldReading(atDistance: distance, timeline: timeline) == replay.selectedMetrics.heartRateBPM,
                "\(label), at \(distance) m"
            )
        }
    }

    @Test func testSteppedChartAndReplayAgreeAcrossARecordingGapAtRepeatedDistance() {
        let positions: [(seconds: Double, metres: Double, segment: Int)] = [
            (0, 0, 0), (30, 100, 0), (45, 100, 0), (100, 100, 1), (130, 200, 1)
        ]
        let points = positions.map {
            RoutePoint(
                timestamp: Fixtures.start.addingTimeInterval($0.seconds),
                latitude: 1, longitude: 103,
                distanceFromStartMeters: $0.metres,
                elapsedSeconds: $0.seconds, routeSegmentIndex: $0.segment
            )
        }
        let workout = Fixtures.workout(
            routePoints: points,
            series: Fixtures.series([(0, 110), (30, 120), (45, 130), (100, 150), (130, 155)])
        )
        let plan = HeartRateChartPlan.plan(for: workout)
        let replay = PlaybackEngine()
        replay.load(workout)
        #expect(plan.heldValuesByRoutePoint == [110, 120, 130, 150, 155])
        let timeline = WorkoutAnalysisContext(workout: workout).timeline
        // At the pause itself the distance seek is still on the stop side:
        // use the latest reading there, not the one after the gap.
        for (distance, expected) in [(99.0, 110.0), (100, 130), (101, 150)] {
            replay.seekToDistance(distance)
            let chart = plan.heldReading(atDistance: distance, timeline: timeline)
            #expect(chart == replay.selectedMetrics.heartRateBPM, "at \(distance) m")
            #expect(chart == expected, "at \(distance) m")
        }
    }

    /// The held values come from one pass over the route and the series, and
    /// name what the accessor names at every point, through readings before the
    /// route, shared times, missing and out-of-range readings, and readings
    /// after it.
    @Test func testHeldValuesMatchTheAccessorAtEveryRoutePoint() throws {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 12),
            series: Fixtures.series([
                (15, nil), (40, 131), (40, 133), (90, 300), (125, 141), (180, nil), (255, 152), (400, 160),
            ])
        )
        let series = try #require(workout.heartRateSeries)

        let values = HeartRateChartPlan.heldValues(at: workout.routePoints, in: series)

        #expect(values == workout.routePoints.indices.map { index in
            workout.heartRateBPM(atRoutePointIndex: index).flatMap {
                MetricValidation.isValidHeartRate($0) ? $0 : nil
            }
        })
    }

    /// One pass, not a search per route point: the series times compared stay
    /// within the two lengths together. A search per point would compare about
    /// fourteen times per point here.
    @Test func testHeldValuesAreFoundInOnePass() {
        let routePoints = (0..<10_000).map { index in
            RoutePoint(
                timestamp: Fixtures.start.addingTimeInterval(Double(index)),
                latitude: 1.3,
                longitude: 103.8,
                elapsedSeconds: Double(index)
            )
        }
        let series = Fixtures.series((0..<5_000).map { (Double($0) * 2, 140) })

        var comparisons = 0
        let values = HeartRateChartPlan.heldValues(at: routePoints, in: series, comparisons: &comparisons)

        #expect(values.count == routePoints.count)
        #expect(comparisons <= routePoints.count + series.count)
    }

    @Test func testAlignedValuesBuildChartDataOnTheDistanceAxis() {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 4),
            series: Fixtures.series([(0, 120), (60, 130)])
        )

        let values = HeartRateChartPlan.plan(for: workout).heldValuesByRoutePoint ?? []
        let data = MetricChartDataBuilder.build(routePoints: workout.routePoints, values: values)

        #expect(data.map(\.distanceKm) == [0, 0.1, 0.2, 0.3])
        #expect(data.map(\.value) == [120, 120, 130, 130])
        #expect(Set(data.map(\.seriesID)).count == 1)
    }

    @Test func testAnInvalidReadingBreaksTheLineInsteadOfBeingDrawnThrough() {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 3),
            series: Fixtures.series([(0, 120), (30, 500), (60, 130)])
        )

        let values = HeartRateChartPlan.plan(for: workout).heldValuesByRoutePoint ?? []
        #expect(values == [120, nil, 130])

        let data = MetricChartDataBuilder.build(routePoints: workout.routePoints, values: values)
        #expect(data.map(\.value) == [120, 130])
        #expect(Set(data.map(\.seriesID)).count == 2, "the two sides of the gap are separate lines")
    }

    @Test func testRunsWithNoHeartRateHaveNoPlan() {
        #expect(HeartRateChartPlan.plan(for: Fixtures.workout()) == HeartRateChartPlan.none)
        #expect(
            HeartRateChartPlan.plan(for: Fixtures.workout(
                source: .gpx,
                routePoints: Fixtures.routePoints(count: 4)
            )) == HeartRateChartPlan.none
        )
    }

    @Test func testASeriesOfOnlyInvalidReadingsHasNoPlan() {
        let invalid = Fixtures.series([(0, 0), (30, 500), (60, nil)])

        #expect(HeartRateChartPlan.plan(for: Fixtures.workout(series: invalid)) == HeartRateChartPlan.none)
        #expect(
            HeartRateChartPlan.plan(for: Fixtures.workout(
                routePoints: Fixtures.routePoints(count: 3),
                series: invalid
            )) == HeartRateChartPlan.none
        )
    }

    // MARK: - Time axis

    @Test func testPlanKindFollowsTheWorkoutsOwnHeartRateSource() {
        let shapes: [(name: String, workout: RunWorkout, source: HeartRateSampleSource)] = [
            ("route-less, no series", Fixtures.workout(), .none),
            (
                "route-less series",
                Fixtures.workout(series: Fixtures.series([(0, 120), (60, 130)])),
                .standaloneSeries
            ),
            (
                "routed, heart rate on the points",
                Fixtures.workout(source: .fit, routePoints: Fixtures.routePoints(count: 3) { _ in 140 }),
                .routePoints
            ),
            (
                "routed, series only",
                Fixtures.workout(
                    routePoints: Fixtures.routePoints(count: 3),
                    series: Fixtures.series([(0, 120), (60, 130)])
                ),
                .standaloneSeries
            ),
            (
                // Heart rate lives in one place. A route that carries its own
                // readings owns them, and the standalone series is dropped.
                "routed, points and a series",
                Fixtures.workout(
                    routePoints: Fixtures.routePoints(count: 3) { _ in 140 },
                    series: Fixtures.series([(0, 90), (60, 95)])
                ),
                .routePoints
            ),
        ]

        for shape in shapes {
            #expect(shape.workout.heartRateSampleSource == shape.source, Comment(rawValue: shape.name))
            switch (HeartRateChartPlan.plan(for: shape.workout), shape.source) {
            case (.none, .none), (.routePoints, .routePoints),
                 (.alignedToRoute, .standaloneSeries), (.timeDomain, .standaloneSeries):
                break
            case (let plan, _):
                Issue.record("\(shape.name): unexpected plan \(plan)")
            }
        }
    }

    @Test func testRecordingGapStartsANewSeries() {
        let samples = Fixtures.series([(0, 120), (60, 125)], segment: 0)
            + Fixtures.series([(600, 130), (660, 135)], segment: 1)

        let points = HeartRateChartPlan.timePoints(from: samples)

        #expect(points.map(\.seriesID) == [1, 1, 2, 2])
        #expect(points.map(\.minutes) == [0, 1, 10, 11])
    }

    @Test func testAnInvalidReadingEndsTheLineOnTheTimeAxis() {
        let points = HeartRateChartPlan.timePoints(
            from: Fixtures.series([(0, 120), (30, 0), (60, 140)])
        )

        #expect(points.map(\.bpm) == [120, 140])
        #expect(points.map(\.seriesID) == [1, 2], "an unreadable reading is a gap, not a value")
        #expect(points.map(\.id) == [0, 1], "the points that remain are identified in order")
    }

    @Test func testReadingsWithoutAFiniteTimeAreSkipped() {
        let points = HeartRateChartPlan.timePoints(
            from: Fixtures.series([(0, 120), (.nan, 130), (60, 140)])
        )

        #expect(points.map(\.bpm) == [120, 140])
    }

    // MARK: - The metric picker

    @Test func testOnlyARouteLessSeriesOpensTheChartOnHeartRate() {
        let timeDomain = HeartRateChartPlan.timeDomain(points: [
            HeartRateTimePoint(id: 0, minutes: 0, bpm: 120, seriesID: 1)
        ])

        #expect(timeDomain.opensOnHeartRate)
        #expect(!HeartRateChartPlan.none.opensOnHeartRate)
        #expect(!HeartRateChartPlan.routePoints.opensOnHeartRate)
        #expect(
            !HeartRateChartPlan.alignedToRoute(valuesByRoutePoint: [120], readings: [120]).opensOnHeartRate,
            "a routed run opens where every routed run does"
        )
    }

    /// The picker never tells a VoiceOver or keyboard user that a chart over
    /// time is over distance.
    @Test func testPickerHintNamesTheAxisTheChartUses() {
        let overTime = HeartRateChartPlan.metricPickerHint(paceSelected: false, chartsOverTime: true)
        #expect(!overTime.contains("distance"), Comment(rawValue: overTime))
        #expect(overTime.contains("over time"), Comment(rawValue: overTime))
        #expect(
            HeartRateChartPlan.metricPickerHint(paceSelected: false, chartsOverTime: false) == "Select the metric shown over distance."
        )
        #expect(
            HeartRateChartPlan.metricPickerHint(paceSelected: true, chartsOverTime: false) == "Active pace uses recorded time and excludes recording gaps."
        )
    }

    @Test func testSelectingARouteLessRunAfterARoutedOneMovesThePickerToHeartRate() {
        let timeDomain = HeartRateChartPlan.timeDomain(points: [
            HeartRateTimePoint(id: 0, minutes: 0, bpm: 120, seriesID: 1)
        ])

        #expect(HeartRateChartPlan.movesPickerToHeartRate(from: .routePoints, to: timeDomain))
        #expect(
            !HeartRateChartPlan.movesPickerToHeartRate(from: timeDomain, to: timeDomain),
            "a metric the user chose on the same kind of run is left alone"
        )
        #expect(!HeartRateChartPlan.movesPickerToHeartRate(from: timeDomain, to: .routePoints))
        #expect(!HeartRateChartPlan.movesPickerToHeartRate(from: .none, to: .routePoints))
    }

    @Test func testPickerOpensOnHeartRateOnlyForARouteLessSeries() {
        let timeDomain = HeartRateChartPlan.timeDomain(points: [
            HeartRateTimePoint(id: 0, minutes: 0, bpm: 120, seriesID: 1)
        ])

        #expect(MetricsChartView.initialMetric(for: timeDomain) == .heartRate)
        #expect(MetricsChartView.initialMetric(for: .routePoints) == .elevation)
    }

    // MARK: - The header and the chart cannot disagree

    @Test func testHeaderAverageIsTheMeanOfTheReadingsTheAlignedChartReports() throws {
        let workout = Fixtures.workout(
            routePoints: Fixtures.routePoints(count: 8),
            series: Fixtures.series([(0, 118), (50, 126), (95, 137), (140, 149), (200, 152)])
        )

        let readings = try #require(HeartRateChartPlan.plan(for: workout).reportedReadings)
        let mean = readings.reduce(0, +) / Double(readings.count)
        let average = try #require(AverageHeartRateDisplay.value(for: workout.summary))

        #expect(abs(average - mean) <= 1e-9)
    }

    @Test func testHeaderAverageIsTheMeanOfTheReadingsTheTimeChartDraws() throws {
        let workout = Fixtures.workout(series: Fixtures.series([(0, 118), (60, 126), (120, 137), (180, 149)]))

        let points = try #require(HeartRateChartPlan.plan(for: workout).timeDomainPoints)
        let model = try #require(TimeDomainHeartRateChartModel.make(points: points))
        let average = try #require(AverageHeartRateDisplay.value(for: workout.summary))

        #expect(abs(average - model.average) <= 1e-9)
        #expect(model.average == 132.5)
        // These readings average 132.5, which two rounding rules would split,
        // so the text the header shows is compared with what the chart says.
        #expect(
            model.spokenSummary.contains("Average \(DisplayFormatter.formatHeartRate(average))."),
            Comment(rawValue: model.spokenSummary)
        )
    }

    // MARK: - The time-domain model

    @Test func testNothingToChartMakesNoModel() {
        #expect(TimeDomainHeartRateChartModel.make(points: []) == nil)
    }

    @Test func testModelSummarisesTheReadings() throws {
        let points = HeartRateChartPlan.timePoints(from: Fixtures.series([(0, 120), (60, 130), (120, 140)]))

        let model = try #require(TimeDomainHeartRateChartModel.make(points: points))

        #expect(model.minimum == 120)
        #expect(model.maximum == 140)
        #expect(model.average == 130)
        #expect(model.durationMinutes == 2)
        #expect(model.sectionCount == 1)
        #expect(model.gapCount == 0)

        // The spoken summary is in time and never claims a distance.
        let summary = model.spokenSummary
        #expect(summary.contains("Heart Rate over time chart"), Comment(rawValue: summary))
        #expect(summary.contains("Time in minutes."), Comment(rawValue: summary))
        #expect(summary.contains("Range 120 bpm to 140 bpm."), Comment(rawValue: summary))
        #expect(summary.contains("Average 130 bpm."), Comment(rawValue: summary))
        #expect(summary.contains("3 readings over 2 minutes."), Comment(rawValue: summary))
        #expect(!summary.localizedCaseInsensitiveContains("distance"), Comment(rawValue: summary))
        #expect(!summary.contains("gap"), Comment(rawValue: summary))
    }

    @Test func testSpokenSummaryNamesRecordingGaps() throws {
        let samples = Fixtures.series([(0, 120), (60, 125)], segment: 0)
            + Fixtures.series([(600, 130), (660, 135)], segment: 1)
        let model = try #require(TimeDomainHeartRateChartModel.make(
            points: HeartRateChartPlan.timePoints(from: samples)
        ))

        #expect(model.sectionCount == 2)
        #expect(model.gapCount == 1)
        #expect(model.spokenSummary.contains("1 recording gap breaks the series."), Comment(rawValue: model.spokenSummary))
    }

    @Test func testSpokenSummaryAgreesInNumber() throws {
        let model = try #require(TimeDomainHeartRateChartModel.make(
            points: HeartRateChartPlan.timePoints(from: Fixtures.series([(0, 120)]))
        ))

        #expect(model.spokenSummary.contains("1 reading over 0 minutes."), Comment(rawValue: model.spokenSummary))
    }

    /// A short run's axis ticks fall between whole minutes, and each must read
    /// differently: a 30-second run's ticks are not all "0 min".
    @Test func testShortRunsAxisTicksAreToldApart() {
        let ticks = [0, 0.1, 0.5]
        #expect(
            ticks.map(TimeDomainHeartRateChartModel.axisLabel(minutes:)) == ["0 min", "0:06", "0:30"]
        )
        #expect(
            [1, 1.5, 30].map(TimeDomainHeartRateChartModel.axisLabel(minutes:)) == ["1 min", "1:30", "30 min"]
        )
    }

    @Test func testEveryReadingIsMarkedOnlyWhileTheyCanBeToldApart() throws {
        func model(readings: Int) throws -> TimeDomainHeartRateChartModel {
            let samples = (0..<readings).map {
                HeartRateSample(elapsedSeconds: Double($0), heartRateBPM: 120 + Double($0 % 20), segmentIndex: 0)
            }
            return try #require(TimeDomainHeartRateChartModel.make(
                points: HeartRateChartPlan.timePoints(from: samples)
            ))
        }

        let limit = TimeDomainHeartRateChartModel.maximumMarkedReadings
        #expect(try model(readings: limit).marksEachReading)
        #expect(try !model(readings: limit + 1).marksEachReading)
    }

    @Test func testDescriptorHasOneSeriesPerSectionAndTheModelsSummary() throws {
        let samples = Fixtures.series([(0, 120), (60, 125)], segment: 0)
            + Fixtures.series([(600, 130), (660, 135)], segment: 1)
        let model = try #require(TimeDomainHeartRateChartModel.make(
            points: HeartRateChartPlan.timePoints(from: samples)
        ))

        let descriptor = TimeDomainHeartRateChartDescriptor(model: model).makeChartDescriptor()

        #expect(descriptor.series.count == 2)
        #expect(descriptor.title == model.title)
        #expect(descriptor.summary == model.spokenSummary)
        #expect(descriptor.series.map { $0.dataPoints.count } == [2, 2])
    }
}
