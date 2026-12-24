import Foundation
import Testing
@testable import RunPlayCore

/// Power and running-dynamics analysis: summary aggregates, the segment-safe
/// best-20-minute window, timeline/split/segment means, the `.power`
/// route-metric mode, and JSON/CSV export fields.
@Suite struct PowerDynamicsAnalysisTests {

    private func point(
        index: Int,
        seconds: Double,
        power: Double? = nil,
        groundContact: Double? = nil,
        verticalOscillation: Double? = nil,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: Date(timeIntervalSinceReferenceDate: seconds),
            latitude: 1.0 + Double(index) * 0.0001,
            longitude: 1.0 + Double(index) * 0.0001,
            altitudeMeters: 10,
            distanceFromStartMeters: Double(index) * 10,
            elapsedSeconds: seconds,
            powerWatts: power,
            groundContactTimeMilliseconds: groundContact,
            verticalOscillationMillimeters: verticalOscillation,
            routeSegmentIndex: segment
        )
    }

    // MARK: - Summary aggregates

    @Test func testPowerAndDynamicsAveragesExcludeInvalidSamples() {
        let points = [
            point(index: 0, seconds: 0, power: 200, groundContact: 240, verticalOscillation: 8),
            point(index: 1, seconds: 10, power: 300, groundContact: 260, verticalOscillation: 10),
            point(index: 2, seconds: 20, power: -5),
            point(index: 3, seconds: 30, power: 9_999),
            point(index: 4, seconds: 40, groundContact: 10_000)
        ]

        let averages = WorkoutAnalyzer.powerAndDynamicsAverages(in: WorkoutTimeline(routePoints: points))

        #expect(averages.averagePowerWatts == 250)
        #expect(averages.maxPowerWatts == 300)
        #expect(averages.averageGroundContactTimeMilliseconds == 250)
        #expect(averages.averageVerticalOscillationMillimeters == 9)
        #expect(averages.averageVerticalRatioPercent == nil)
        #expect(averages.averageStanceTimeBalancePercent == nil)
        #expect(averages.averageStepLengthMeters == nil)
    }

    @Test func testBestTwentyMinutePowerSelectsHighestQualifyingWindow() {
        // 40 minutes at 30-second sampling. Power is 300 W from t=1140 on,
        // so the trailing 1200-second window [t-1200, t] contains only 300 W
        // samples (the sample exactly at the window edge is included).
        var points: [RoutePoint] = []
        for index in 0..<80 {
            let power = index < 38 ? 100.0 : 300.0
            points.append(point(index: index, seconds: Double(index) * 30, power: power))
        }

        let best = WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200)

        #expect(abs((best ?? 0) - 300) <= 0.0001)
    }

    @Test func testBestTwentyMinutePowerRequiresFullWindow() {
        // 19 minutes of samples: no qualifying window.
        var points: [RoutePoint] = []
        for index in 0..<39 {
            points.append(point(index: index, seconds: Double(index) * 30, power: 250))
        }

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testBestTwentyMinutePowerAcceptsIrregularSampleSpacing() {
        // 7-second sampling never lands a sample exactly 1,200 s after
        // another: 1,200 / 7 is not an integer. The 1,204 s segment still
        // holds a 20-minute window and its trailing window means 250 W.
        var points: [RoutePoint] = []
        for index in 0...172 {
            points.append(point(index: index, seconds: Double(index) * 7, power: 250))
        }

        let best = WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200)

        #expect(abs((best ?? 0) - 250) <= 0.0001)
    }

    @Test func testBestTwentyMinutePowerStillRequiresAFullSegment() {
        // 7-second sampling, but the segment is 1,190 s, short of the 1,193 s
        // minimum span (1,200 s less one normal gap).
        var points: [RoutePoint] = []
        for index in 0...170 {
            points.append(point(index: index, seconds: Double(index) * 7, power: 250))
        }

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testBestTwentyMinutePowerRejectsStretchAfterAStopInsideOneSegment() {
        // 25 minutes at 250 W, then a 25-minute stop that is still one route
        // segment (no pause), then 10 minutes at 400 W. The stretch after the
        // stop does not cover a 20-minute window and must not win.
        var points = (0...150).map { index in
            point(index: index, seconds: Double(index) * 10, power: 250)
        }
        let resume = 1_500.0 + 25 * 60
        for index in 0...60 {
            points.append(point(
                index: 151 + index,
                seconds: resume + Double(index) * 10,
                power: 400
            ))
        }

        let best = WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200)

        #expect(abs((best ?? 0) - 250) <= 0.0001)
    }

    private func powerPoints(
        interval: Double,
        intervals: Int,
        gapAt: Int,
        gap: Double
    ) -> [RoutePoint] {
        var seconds = 0.0
        return (0...intervals).map { index in
            if index > 0 {
                seconds += index - 1 == gapAt ? gap : interval
            }
            return point(index: index, seconds: seconds, power: 250)
        }
    }

    @Test func testBestTwentyMinutePowerRejectsFourMinutesAroundA16MinuteStop() {
        // 2 minutes at 250 W, a 16-minute stop within the segment, then 2
        // minutes at 400 W: 4 minutes of effort spans exactly 20 minutes.
        var points = (0...12).map { index in
            point(index: index, seconds: Double(index) * 10, power: 250)
        }
        for index in 0...12 {
            points.append(point(
                index: 13 + index,
                seconds: 1_080 + Double(index) * 10,
                power: 400
            ))
        }

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testBestTwentyMinutePowerCountsAGapAtTheThreshold() {
        // 20-second sampling: the normal gap is 20 s and the allowed gap is
        // max(3 x 20, 30) = 60 s. A 60 s gap is exactly at the threshold.
        let points = powerPoints(interval: 20, intervals: 60, gapAt: 30, gap: 60)

        let best = WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200)

        #expect(abs((best ?? 0) - 250) <= 0.0001)
    }

    @Test func testBestTwentyMinutePowerRejectsAGapJustOverTheThreshold() {
        let points = powerPoints(interval: 20, intervals: 60, gapAt: 30, gap: 60.1)

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testBestTwentyMinutePowerAveragesTheTwoMiddleGaps() {
        // 80 gaps: 4 x 5 s, 36 x 10 s, 40 x 20 s. Their median is (10 + 20) / 2
        // = 15 s, so the minimum span is 1,200 - 15 = 1,185 s. The 1,180 s
        // total is just short; using the upper middle gap (20 s) would accept.
        var points = [point(index: 0, seconds: 0, power: 250)]
        var seconds = 0.0
        let gaps = Array(repeating: 5.0, count: 4)
            + Array(repeating: 10.0, count: 36)
            + Array(repeating: 20.0, count: 40)
        for (offset, gap) in gaps.enumerated() {
            seconds += gap
            points.append(point(index: offset + 1, seconds: seconds, power: 250))
        }

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testBestTwentyMinutePowerCountsA30SecondGapOnOneSecondSampling() {
        // The floor is 30 s: on a 1-second recording a 30 s dropout is
        // allowed even though 3 x the normal gap is only 3 s.
        let points = powerPoints(interval: 1, intervals: 1_200, gapAt: 600, gap: 30)

        let best = WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200)

        #expect(abs((best ?? 0) - 250) <= 0.0001)
    }

    @Test func testBestTwentyMinuteWindowNeverSpansSegments() {
        // Two 15-minute segments of constant power; no 20-minute window fits
        // inside either segment, so the best value is nil even though the
        // whole run spans 30 minutes.
        var points: [RoutePoint] = []
        for index in 0..<30 {
            points.append(point(
                index: index,
                seconds: Double(index) * 30,
                power: index < 30 ? 250 : 250,
                segment: 0
            ))
        }
        for index in 30..<60 {
            points.append(point(
                index: index,
                seconds: Double(index) * 30,
                power: 250,
                segment: 1
            ))
        }

        #expect(WorkoutAnalyzer.bestTimeWindowMeanPower(in: points, windowSeconds: 1_200) == nil)
    }

    @Test func testSummaryJSONWithoutPowerFieldsDecodesNil() throws {
        let json = """
        {
          "totalDistanceMeters": 1000,
          "totalElapsedSeconds": 300,
          "totalActiveSeconds": 300,
          "totalPausedSeconds": 0,
          "totalMovingSeconds": 300,
          "totalStoppedSeconds": 0,
          "movingPaceSecondsPerKilometer": 300,
          "movingAverageSpeedMetersPerSecond": 3.33,
          "averagePaceSecondsPerKilometer": 300,
          "elapsedPaceSecondsPerKilometer": 300,
          "averageSpeedMetersPerSecond": 3.33,
          "elapsedAverageSpeedMetersPerSecond": 3.33,
          "elevationGainMeters": 0,
          "elevationLossMeters": 0
        }
        """
        let summary = try JSONDecoder().decode(
            RunSummary.self,
            from: Data(json.utf8)
        )

        #expect(summary.averagePowerWatts == nil)
        #expect(summary.maxPowerWatts == nil)
        #expect(summary.best20MinutePowerWatts == nil)
        #expect(summary.averageGroundContactTimeMilliseconds == nil)
    }

    // MARK: - Timeline, splits, segments

    @Test func testEndToEndAnalysisPopulatesSummarySplitsAndSegments() throws {
        // 2.5 km at 10 m / 4 s spacing with alternating power.
        var points: [RoutePoint] = []
        for index in 0..<250 {
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index) * 4),
                latitude: 1.0 + Double(index) * 0.00009,
                longitude: 1.0,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(index) * 10,
                elapsedSeconds: Double(index) * 4,
                heartRateBPM: 150,
                powerWatts: index.isMultiple(of: 2) ? 220 : 260,
                groundContactTimeMilliseconds: 250,
                verticalOscillationMillimeters: 9,
                routeSegmentIndex: 0
            ))
        }
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Power Run"),
            source: .fit,
            routePoints: points
        )

        try WorkoutAnalyzer().normalizeAndAnalyze(&workout, distancePolicy: .useSuppliedDistancesPerSegment)

        // Summary aggregates over alternating 220/260 → mean 240 (small
        // tolerance: normalization may drop isolated points, shifting parity).
        #expect(abs((workout.summary.averagePowerWatts ?? 0) - 240) <= 0.5)
        #expect(workout.summary.maxPowerWatts == 260)
        // The run spans 1000 s (< 1200 s): no qualifying 20-minute window.
        #expect(workout.summary.best20MinutePowerWatts == nil)
        #expect(workout.summary.averageGroundContactTimeMilliseconds == 250)
        #expect(workout.summary.averageVerticalOscillationMillimeters == 9)

        // Splits carry per-split means.
        let firstSplit = try #require(workout.splits.first)
        #expect(abs((firstSplit.averagePowerWatts ?? 0) - 240) <= 0.5)

        // Segment highlights carry power. A 2.49 km run at 400 s/km has at
        // least the fastest 400 m highlight.
        let segment = try #require(workout.segments.first)
        #expect(try abs(#require(segment.averagePowerWatts) - 240) <= 1.5)
    }

    @Test func testTimelineAveragePowerOverDistanceRange() throws {
        let timeline = WorkoutTimeline(
            routePoints: [
                point(index: 0, seconds: 0, power: 100),
                point(index: 10, seconds: 40, power: 200),
                point(index: 20, seconds: 80, power: 300),
                point(index: 30, seconds: 120, power: 9_999)
            ],
            elevationProfile: ElevationProfile(routePoints: [])
        )

        let average = try #require(timeline.averagePower(from: 0, to: 200))
        // The invalid 9,999 W sample is excluded, not averaged in.
        #expect(abs(average - 200) <= 0.001)
    }

    // MARK: - Route metric power mode

    @Test func testPowerProfileProducesScaleAndBuckets() throws {
        var points: [RoutePoint] = []
        for index in 0..<60 {
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index) * 5),
                latitude: 1.0 + Double(index) * 0.0001,
                longitude: 1.0,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(index) * 10,
                elapsedSeconds: Double(index) * 5,
                powerWatts: 180 + Double(index % 12) * 8,
                routeSegmentIndex: 0
            ))
        }
        let context = WorkoutAnalysisContext(
            routePoints: points,
            elevationProfile: ElevationProfile(routePoints: points)
        )

        let profile = try RouteMetricProfileBuilder().build(
            routePoints: points,
            context: context,
            mode: .power
        )

        #expect(profile.scale != nil)
        #expect(profile.scale?.direction == .higherIsMore)
        #expect(profile.validCoverageFraction > 0.99)
        #expect(profile.intervals.allSatisfy { $0.bucket != .noData })
    }

    @Test func testPowerModeUnavailableWithoutPowerData() throws {
        var points: [RoutePoint] = []
        for index in 0..<20 {
            points.append(point(index: index, seconds: Double(index) * 5))
        }
        let context = WorkoutAnalysisContext(
            routePoints: points,
            elevationProfile: ElevationProfile(routePoints: points)
        )

        let availability = try RouteMetricProfileBuilder().availability(
            routePoints: points,
            context: context
        )

        #expect(!availability.power)
        #expect(WorkoutRouteColorMode.power.unavailableReason != nil)
        #expect(!availability.isAvailable(.power))
        #expect(
            WorkoutRouteColorMode.power.relativeScaleCaption == "Relative power within this workout"
        )
    }

    // MARK: - Exports

    @Test func testExportSummaryCarriesPowerDynamicsAndDeveloperFields() throws {
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Power Run"),
            source: .fit,
            routePoints: [point(index: 0, seconds: 0, power: 250, groundContact: 250)]
        )
        workout.summary.averagePowerWatts = 250
        workout.summary.maxPowerWatts = 310
        workout.summary.best20MinutePowerWatts = 295
        workout.summary.averageGroundContactTimeMilliseconds = 252
        workout.summary.averageStepLengthMeters = 1.05
        workout.developerFieldSummary = WorkoutDeveloperFieldSummary(
            sources: [],
            fields: [],
            powerSourceDeveloperDataIndex: 0,
            powerSourceIsNativeRecordField: false,
            dynamicsSourceIsNativeRecordField: false,
            notes: []
        )

        let export = WorkoutExportSummary(workout: workout, segments: [])

        #expect(export.averagePowerWatts == 250)
        #expect(export.maxPowerWatts == 310)
        #expect(export.best20MinutePowerWatts == 295)
        let dynamics = try #require(export.runningDynamics)
        #expect(dynamics.averageGroundContactTimeMilliseconds == 252)
        #expect(abs((dynamics.averageStepLengthMeters ?? 0) - 1.05) <= 0.0001)
        #expect(export.developerFields != nil)

        let encoded = try JSONEncoder().encode(export)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        #expect(json.contains("\"averagePowerWatts\""))
        #expect(json.contains("\"best20MinutePowerWatts\""))
        #expect(json.contains("\"runningDynamics\""))
        #expect(json.contains("\"developerFields\""))
    }

    @Test func testExportSummaryOmitsDynamicsWhenAbsent() throws {
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Plain Run"),
            source: .gpx,
            routePoints: [point(index: 0, seconds: 0)]
        )
        let export = WorkoutExportSummary(workout: workout, segments: [])

        #expect(export.averagePowerWatts == nil)
        #expect(export.runningDynamics?.averageGroundContactTimeMilliseconds == nil)
        #expect(export.developerFields == nil)
    }

    @Test func testCSVExportsCarryPowerColumnsAndDynamicsSection() {
        var workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Power Run"),
            source: .fit,
            routePoints: [point(index: 0, seconds: 0, power: 240)]
        )
        workout.summary.averagePowerWatts = 240
        workout.summary.best20MinutePowerWatts = 280
        workout.splits = [
            RunSplit(
                splitIndex: 1,
                elapsedSeconds: 300,
                paceSecondsPerKilometer: 300,
                averagePowerWatts: 240,
                startDistanceMeters: 0,
                endDistanceMeters: 1_000
            )
        ]

        let splitsCSV = ExportService().generateSplitsCSV(workout: workout)
        #expect(splitsCSV.contains("Avg_Power_W"))
        #expect(splitsCSV.contains("240"))

        let combined = ExportService().generateCombinedCSV(workout: workout, segments: [])
        #expect(combined.contains("# Running Dynamics"))
        // Metric, value and unit in one row.
        #expect(combined.contains("Average Power,240,W"))
        #expect(combined.contains("Best 20 Minute Power,280,W"))

        // Without power the dynamics section is omitted entirely.
        var plain = RunWorkout(
            metadata: WorkoutMetadata(name: "Plain Run"),
            source: .gpx,
            routePoints: [point(index: 0, seconds: 0)]
        )
        plain.splits = []
        let plainCombined = ExportService().generateCombinedCSV(workout: plain, segments: [])
        #expect(!plainCombined.contains("# Running Dynamics"))
    }
}
