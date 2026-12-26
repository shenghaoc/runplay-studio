import Foundation
import Testing
@testable import RunPlayCore

/// `WorkoutComparisonService` and the `WorkoutComparison` models. The demo
/// pair is the committed files `RunPlayStudio/Resources/sample_run.json` and
/// `RunPlayStudio/Resources/fixtures/comparison_park_run.json`, read by path.
@Suite struct WorkoutComparisonServiceTests {

    let service = WorkoutComparisonService()

    // MARK: - Summary Comparison

    @Test func testIdenticalWorkoutsGiveZeroDeltas() {
        let workout = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: workout, comparison: workout)

        #expect(abs(summary.distanceDeltaMeters - 0) <= 0.1)
        #expect(abs(summary.elapsedTimeDeltaSeconds - 0) <= 0.1)
        #expect(abs(summary.paceDeltaSecondsPerKm - 0) <= 0.1)
    }

    @Test func testDifferentPauseDurationsSeparateBothClocksAndKeepActivePaceEqual() {
        let paused = createPauseComparisonWorkout(pauseSeconds: 120)
        let uninterrupted = createPauseComparisonWorkout(pauseSeconds: 0)

        let summary = service.compare(primary: paused, comparison: uninterrupted)

        #expect(abs(summary.elapsedTimeDeltaSeconds - 120) <= 0.001)
        #expect(abs(summary.activeTimeDeltaSeconds - 0) <= 0.001)
        #expect(abs(summary.pausedTimeDeltaSeconds - 120) <= 0.001)
        #expect(abs(summary.paceDeltaSecondsPerKm - 0) <= 0.001)
        #expect(abs(summary.elapsedPaceDeltaSecondsPerKm - 120) <= 0.001)
        #expect(summary.winner == .tie)
        #expect(summary.warnings.contains(.differentPauseDurations))
    }

    @Test func testTrafficLightStopComparisonExposesEstimatedMovementDeltas() throws {
        let stopped = createTrafficLightComparisonWorkout(includesStop: true)
        let uninterrupted = createTrafficLightComparisonWorkout(includesStop: false)

        let summary = service.compare(primary: stopped, comparison: uninterrupted)
        let metrics = service.metricsAtDistance(
            stopped.summary.totalDistanceMeters,
            primary: stopped,
            comparison: uninterrupted
        )

        #expect(abs(summary.primaryMovingSeconds - 40) <= 0.001)
        #expect(abs(summary.comparisonMovingSeconds - 70) <= 0.001)
        #expect(abs(summary.movingTimeDeltaSeconds - (-30)) <= 0.001)
        #expect(abs(summary.primaryStoppedSeconds - 30) <= 0.001)
        #expect(abs(summary.comparisonStoppedSeconds - 0) <= 0.001)
        #expect(abs(summary.stoppedTimeDeltaSeconds - 30) <= 0.001)
        #expect(abs(summary.movingPaceDeltaSecondsPerKm - (-250)) <= 0.001)
        #expect(summary.warnings.contains(.movementEstimated))
        #expect(try abs(#require(metrics.primaryMovingSeconds) - 40) <= 0.001)
        #expect(try abs(#require(metrics.comparisonMovingSeconds) - 70) <= 0.001)
        #expect(try abs(#require(metrics.primaryStoppedSeconds) - 30) <= 0.001)
        #expect(try abs(#require(metrics.comparisonStoppedSeconds) - 0) <= 0.001)
    }

    @Test func testPauseDurationWarningUsesThirtySecondThreshold() {
        let uninterrupted = createPauseComparisonWorkout(pauseSeconds: 0)
        let belowThreshold = service.compare(
            primary: createPauseComparisonWorkout(pauseSeconds: 29),
            comparison: uninterrupted
        )
        let atThreshold = service.compare(
            primary: createPauseComparisonWorkout(pauseSeconds: 30),
            comparison: uninterrupted
        )

        #expect(!belowThreshold.warnings.contains(.differentPauseDurations))
        #expect(atThreshold.warnings.contains(.differentPauseDurations))
    }

    @Test func testSelectedDistanceComparisonExposesElapsedAndActiveDeltas() {
        let paused = createPauseComparisonWorkout(pauseSeconds: 120)
        let uninterrupted = createPauseComparisonWorkout(pauseSeconds: 0)

        let metrics = service.metricsAtDistance(
            750,
            primary: paused,
            comparison: uninterrupted
        )

        #expect(abs((metrics.primaryElapsedSeconds ?? -1) - 345) <= 0.001)
        #expect(abs((metrics.comparisonElapsedSeconds ?? -1) - 225) <= 0.001)
        #expect(abs((metrics.elapsedTimeDeltaSeconds ?? -1) - 120) <= 0.001)
        #expect(abs((metrics.primaryActiveSeconds ?? -1) - 225) <= 0.001)
        #expect(abs((metrics.comparisonActiveSeconds ?? -1) - 225) <= 0.001)
        #expect(abs((metrics.activeTimeDeltaSeconds ?? -1) - 0) <= 0.001)
        #expect(abs((metrics.paceDeltaSecondsPerKm ?? -1) - 0) <= 0.001)
    }

    @Test func testSelectedTerminalDistanceIncludesSameSegmentStationaryTime() {
        let start = Date()
        let primary = RunWorkout(routePoints: [
            RoutePoint(timestamp: start, latitude: 1, longitude: 1, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(300), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 300),
            RoutePoint(timestamp: start.addingTimeInterval(400), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 400)
        ])
        let comparison = RunWorkout(routePoints: [
            RoutePoint(timestamp: start, latitude: 1, longitude: 1, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(300), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 300),
            RoutePoint(timestamp: start.addingTimeInterval(350), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 350)
        ])

        let metrics = service.metricsAtDistance(1_000, primary: primary, comparison: comparison)

        #expect(abs((metrics.primaryElapsedSeconds ?? -1) - 400) <= 0.001)
        #expect(abs((metrics.primaryActiveSeconds ?? -1) - 400) <= 0.001)
        #expect(abs((metrics.comparisonElapsedSeconds ?? -1) - 350) <= 0.001)
        #expect(abs((metrics.comparisonActiveSeconds ?? -1) - 350) <= 0.001)
        #expect(abs((metrics.elapsedTimeDeltaSeconds ?? -1) - 50) <= 0.001)
        #expect(abs((metrics.activeTimeDeltaSeconds ?? -1) - 50) <= 0.001)
    }

    @Test func testSummaryDeltaFormattingShowsDirection() {
        let faster = createSampleWorkout(distance: 5000, pace: 270)
        let slower = createSampleWorkout(distance: 5000, pace: 330)

        let summary = service.compare(primary: faster, comparison: slower)

        #expect(summary.distanceDeltaFormatted == "0.00 km even")
        #expect(summary.elapsedTimeDeltaFormatted == "-5:00 shorter")
        #expect(summary.paceDeltaFormatted == "-1:00 /km faster")
    }

    @Test func testLongerRunGivesCorrectDistanceDelta() {
        let longer = createSampleWorkout(distance: 10000, pace: 300)
        let shorter = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: longer, comparison: shorter)

        #expect(abs(summary.distanceDeltaMeters - 5000) <= 10)
        #expect(summary.distanceDeltaFormatted == "+5.00 km longer")
        #expect(summary.warnings.contains(.differentDistances))
    }

    @Test func testWinnerIsCorrect() {
        let faster = createSampleWorkout(distance: 5000, pace: 270)
        let slower = createSampleWorkout(distance: 5000, pace: 330)

        let summary1 = service.compare(primary: faster, comparison: slower)
        #expect(summary1.winner == .primary)

        let summary2 = service.compare(primary: slower, comparison: faster)
        #expect(summary2.winner == .comparison)
    }

    @Test func testMaxHeartRateDeltaIsReportedWhenAvailable() {
        var primary = createSampleWorkout(distance: 5000, pace: 300)
        var comparison = createSampleWorkout(distance: 5000, pace: 300)
        primary.summary.maxHeartRateBPM = 182
        comparison.summary.maxHeartRateBPM = 171

        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.maxHRDelta == 11)
        #expect(summary.maxHRDeltaFormatted == "+11 bpm higher")
    }

    @Test func testSimilarPaceIsTie() {
        let run1 = createSampleWorkout(distance: 5000, pace: 300)
        let run2 = createSampleWorkout(distance: 5000, pace: 303) // Only 3 sec difference
        let summary = service.compare(primary: run1, comparison: run2)

        #expect(summary.winner == .tie)
    }

    @Test func testDemoComparisonFixturesCompareSafely() throws {
        let primary = try loadFixture("sample_run.json")
        let comparison = try loadFixture("fixtures/comparison_park_run.json")

        let summary = service.compare(primary: primary, comparison: comparison)
        let splits = service.compareSplits(primary: primary, comparison: comparison)
        let metrics = service.compareMetricsOverDistance(primary: primary, comparison: comparison)

        #expect(primary.id != comparison.id)
        #expect(!summary.primaryTitle.isEmpty)
        #expect(!summary.comparisonTitle.isEmpty)
        #expect(!summary.warnings.contains(.differentRouteShape))
        #expect(!summary.warnings.contains(.differentDistances))
        #expect(splits.count == 6)
        #expect(splits.allSatisfy { $0.primarySplit != nil && $0.comparisonSplit != nil })
        #expect(metrics.count > 10, "Demo fixtures should produce enough chart points")
        #expect((metrics.last?.distanceMeters ?? .infinity) <= min(primary.summary.totalDistanceMeters, comparison.summary.totalDistanceMeters))
    }

    // MARK: - Split Comparison

    @Test func testDifferentSplitCountHandled() {
        let primary = createSampleWorkout(distance: 5000, pace: 300)
        let comparison = createSampleWorkout(distance: 3000, pace: 300)
        let splits = service.compareSplits(primary: primary, comparison: comparison)

        // Should have splits for the longer workout
        #expect(splits.count > 0)

        // Later splits should have nil for the shorter workout
        if splits.count > 3 {
            #expect(splits.last?.comparisonSplit == nil)
        }
    }

    @Test func testSplitWinnerIsCorrect() {
        let primary = createSampleWorkout(distance: 5000, pace: 270) // Faster
        let comparison = createSampleWorkout(distance: 5000, pace: 330) // Slower
        let splits = service.compareSplits(primary: primary, comparison: comparison)

        // All splits should have a winner (not unavailable)
        for split in splits where split.winner != .unavailable {
            // Winner should be consistent
            #expect(split.winner != .tie, "Different paces should not tie")
        }
    }

    @Test func testSplitDeltaFormattingShowsDirection() {
        let primary = createSampleWorkout(distance: 5000, pace: 270)
        let comparison = createSampleWorkout(distance: 5000, pace: 330)

        let split = service.compareSplits(primary: primary, comparison: comparison)[0]

        #expect(split.splitIndex == 1)
        #expect(split.formattedPaceDelta == "-1:00 /km faster")
    }

    // MARK: - Recorded Lap Comparison

    @Test func testRecordedLapComparisonPairsOrdinallyAndReportsCaveats() throws {
        let primary = RunWorkout(recordedLaps: [
            recordedLap(index: 1, distance: 1_000, activeSeconds: 300, trigger: .manual),
            recordedLap(index: 2, distance: 1_000, activeSeconds: 310, trigger: .distance)
        ])
        let comparison = RunWorkout(recordedLaps: [
            recordedLap(index: 1, distance: 800, activeSeconds: 280, trigger: .time)
        ])

        let rows = service.compareRecordedLaps(primary: primary, comparison: comparison)

        #expect(rows.count == 2)
        #expect(try #require(rows.first).lapIndex == 1)
        #expect(rows[0].activePaceDeltaSecondsPerKm != nil)
        #expect(rows[0].caveats.contains("Trigger types differ"))
        #expect(rows[0].caveats.contains("Lap distances differ materially"))
        #expect(rows[0].caveats.contains("Lap counts differ (2 vs 1)"))
        #expect(rows[1].comparisonLap == nil)
        #expect(rows[1].winner == .unavailable)
    }

    @Test func testRecordedLapComparisonWithOneMissingCollectionStaysUnavailable() throws {
        let primary = RunWorkout(recordedLaps: [
            recordedLap(index: 1, distance: 1_000, activeSeconds: 300, trigger: .manual)
        ])

        let row = try #require(
            service.compareRecordedLaps(primary: primary, comparison: RunWorkout()).first
        )

        #expect(row.comparisonLap == nil)
        #expect(row.activePaceDeltaSecondsPerKm == nil)
        #expect(row.winner == .unavailable)
        #expect(row.caveats.contains("Comparison run has no recorded laps"))
    }

    @Test func testRecordedLapComparisonDoesNotTreatUnavailablePaceAsWinner() throws {
        let zeroDistance = recordedLap(
            index: 1,
            distance: 0,
            activeSeconds: 60,
            trigger: .manual
        )
        let regular = recordedLap(
            index: 1,
            distance: 1_000,
            activeSeconds: 300,
            trigger: .manual
        )

        let row = try #require(
            service.compareRecordedLaps(
            primary: RunWorkout(recordedLaps: [zeroDistance]),
            comparison: RunWorkout(recordedLaps: [regular])
        ).first
        )

        #expect(row.activePaceDeltaSecondsPerKm == nil)
        #expect(row.movingPaceDeltaSecondsPerKm == nil)
        #expect(row.winner == .unavailable)
    }

    // MARK: - Metric Series

    @Test func testMetricSeriesFiltersNonFiniteValues() {
        var primary = createSampleWorkout(distance: 5000, pace: 300)
        var comparison = createSampleWorkout(distance: 5000, pace: 330)
        // The first step, from point 0 to point 1, has point 1's speed.
        primary.routePoints[1].speedMetersPerSecond = .nan
        primary.routePoints[0].altitudeMeters = .infinity
        comparison.routePoints[0].heartRateBPM = .nan

        let metrics = service.compareMetricsOverDistance(primary: primary, comparison: comparison)

        #expect(metrics.first?.primaryPace == nil)
        #expect(metrics.first?.primaryElevation == nil)
        #expect(metrics.first?.comparisonHR == nil)
    }

    @Test func testInvalidMetricSampleIntervalReturnsEmptySeries() {
        let primary = createSampleWorkout(distance: 5000, pace: 300)
        let comparison = createSampleWorkout(distance: 5000, pace: 330)

        let metrics = service.compareMetricsOverDistance(
            primary: primary,
            comparison: comparison,
            sampleIntervalMeters: 0
        )

        #expect(metrics.isEmpty)
    }

    @Test func testTinyMetricIntervalIsBoundedAndStillCoversCommonEndpoint() throws {
        let start = Date()
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(100), latitude: 1.001, longitude: 103, altitudeMeters: 20, distanceFromStartMeters: 1_000_000_000, elapsedSeconds: 100)
        ]
        let primary = RunWorkout(routePoints: points)
        let comparison = RunWorkout(routePoints: points)

        let metrics = service.compareMetricsOverDistance(
            primary: primary,
            comparison: comparison,
            sampleIntervalMeters: .leastNonzeroMagnitude
        )

        #expect(metrics.count == 1_000)
        #expect(try abs(#require(metrics.last).distanceMeters - 1_000_000_000) <= 0.001)
    }

    // MARK: - Warnings

    @Test func testMissingHRWarning() {
        let primary = createSampleWorkout(distance: 5000, pace: 300, includeHR: false)
        let comparison = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.warnings.contains(.missingHeartRate))
    }

    @Test func testMissingElevationWarning() {
        let primary = createSampleWorkout(distance: 5000, pace: 300, includeElevation: false)
        let comparison = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.warnings.contains(.missingElevation))
        #expect(summary.primaryElevationGainMeters == nil)
        #expect(summary.comparisonElevationGainMeters != nil)
        #expect(summary.elevationGainDeltaMeters == nil)
        #expect(summary.elevationGainDeltaFormatted == "N/A")
    }

    @Test func testElevationGainComparisonUsesCorrectedProfilesInsteadOfStoredSummaryValues() throws {
        var noisyFlat = createSampleWorkout(distance: 5_000, pace: 300)
        for index in noisyFlat.routePoints.indices {
            noisyFlat.routePoints[index].altitudeMeters = 100 + Double((index % 3) - 1)
        }
        noisyFlat.summary.elevationGainMeters = 999
        let climb = createSampleWorkout(distance: 5_000, pace: 300)

        let summary = service.compare(primary: noisyFlat, comparison: climb)

        #expect(try abs(#require(summary.primaryElevationGainMeters) - 0) <= 1)
        #expect(try abs(#require(summary.comparisonElevationGainMeters) - 30) <= 3)
        #expect(try abs(#require(summary.elevationGainDeltaMeters) - (-30)) <= 3)
    }

    @Test func testFewPointsWarning() {
        let primary = createShortWorkout()
        let comparison = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.warnings.contains(.tooFewPoints))
    }

    @Test func testInsufficientOverlapWarning() {
        let primary = createSampleWorkout(distance: 200, pace: 300)
        let comparison = createSampleWorkout(distance: 5000, pace: 300)
        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.warnings.contains(.insufficientOverlap))
    }

    @Test func testDifferentRouteShapeWarning() {
        let primary = createSampleWorkout(distance: 5000, pace: 300)
        var comparison = createSampleWorkout(distance: 5000, pace: 300)
        comparison.routePoints = comparison.routePoints.map { point in
            var shifted = point
            shifted.latitude += 0.1
            return shifted
        }

        let summary = service.compare(primary: primary, comparison: comparison)

        #expect(summary.warnings.contains(.differentRouteShape))
        #expect(ComparisonWarning.differentRouteShape.rawValue == "Routes differ; comparison based on distance")
    }

    // MARK: - Distance Selection Interpolation

    @Test func testMetricsAtDistancePaceDelta() {
        let primary = createSampleWorkout(distance: 5000, pace: 270) // 4:30/km
        let comparison = createSampleWorkout(distance: 5000, pace: 330) // 5:30/km

        let metrics = service.metricsAtDistance(2500, primary: primary, comparison: comparison)

        // Pace delta should indicate primary is faster (negative)
        if let delta = metrics.paceDeltaSecondsPerKm {
            #expect(delta.isFinite)
            #expect(delta < 0, "Primary with shorter elapsed time should have lower pace delta")
        }
    }

    @Test func testMetricsAtDistanceEmptyRoute() {
        let primary = RunWorkout(routePoints: [])
        let comparison = createSampleWorkout(distance: 5000, pace: 300)

        let metrics = service.metricsAtDistance(2500, primary: primary, comparison: comparison)

        // Primary is empty, so primary metrics are nil
        #expect(metrics.primaryElapsedSeconds == nil)
        #expect(metrics.primaryPaceSecondsPerKm == nil)
        // Comparison still has data, so its metrics are non-nil
        #expect(metrics.comparisonElapsedSeconds != nil)
        // Time/pace delta are nil because primary is missing
        #expect(metrics.elapsedTimeDeltaSeconds == nil)
        #expect(metrics.paceDeltaSecondsPerKm == nil)
    }

    @Test func testMetricsAtDistanceOnePointRoute() {
        let singlePoint = RunWorkout(routePoints: [
            RoutePoint(timestamp: Date(), latitude: 37.7749, longitude: -122.4194,
                       altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0,
                       paceSecondsPerKilometer: 300)
        ])
        let comparison = createSampleWorkout(distance: 5000, pace: 300)

        let metrics = service.metricsAtDistance(0, primary: singlePoint, comparison: comparison)

        #expect(metrics.primaryElapsedSeconds != nil)
        #expect(metrics.comparisonElapsedSeconds != nil)
    }

    @Test func testMetricsAtDistanceDifferentLengths() {
        let primary = createSampleWorkout(distance: 10000, pace: 300)
        let comparison = createSampleWorkout(distance: 3000, pace: 330)

        // At 2.5 km, both should have values
        let metrics2500 = service.metricsAtDistance(2500, primary: primary, comparison: comparison)
        #expect(metrics2500.primaryElapsedSeconds != nil)
        #expect(metrics2500.comparisonElapsedSeconds != nil)
        #expect(metrics2500.elapsedTimeDeltaSeconds != nil)

        // At 5 km, primary still has data, comparison gets clamped to 3000m
        let metrics5000 = service.metricsAtDistance(5000, primary: primary, comparison: comparison)
        #expect(metrics5000.primaryElapsedSeconds != nil)
        #expect(metrics5000.comparisonElapsedSeconds != nil) // Clamped to 3000m
        #expect(metrics5000.elapsedTimeDeltaSeconds != nil)

        // At 0, both should be at start
        let metrics0 = service.metricsAtDistance(0, primary: primary, comparison: comparison)
        #expect(metrics0.primaryElapsedSeconds != nil)
        #expect(metrics0.comparisonElapsedSeconds != nil)
    }

    @Test func testMetricsAtNegativeDistance() {
        let primary = createSampleWorkout(distance: 5000, pace: 300)
        let comparison = createSampleWorkout(distance: 5000, pace: 330)

        let metrics = service.metricsAtDistance(-100, primary: primary, comparison: comparison)

        // Should return safe defaults
        #expect(metrics.selectedDistanceMeters == 0)
    }

    // MARK: - ComparisonDistanceMetrics Formatting

    @Test func testComparisonDistanceMetricsFormatting() {
        let metrics = ComparisonDistanceMetrics(
            selectedDistanceMeters: 2500,
            primaryElapsedSeconds: 750,
            comparisonElapsedSeconds: 825,
            elapsedTimeDeltaSeconds: -75,
            primaryPaceSecondsPerKm: 300,
            comparisonPaceSecondsPerKm: 330,
            paceDeltaSecondsPerKm: -60
        )

        #expect(metrics.selectedDistanceFormatted == "2.50 km")
        #expect(metrics.primaryElapsedFormatted == "12:30")
        #expect(metrics.comparisonElapsedFormatted == "13:45")
        #expect(metrics.timeDeltaFormatted == "-1:15 shorter")
        #expect(metrics.primaryPaceFormatted == "5:00 /km")
        #expect(metrics.comparisonPaceFormatted == "5:30 /km")
        #expect(metrics.paceDeltaFormatted == "-1:00 /km faster")
    }

    @Test func testComparisonDistanceMetricsNilValues() {
        let metrics = ComparisonDistanceMetrics(
            selectedDistanceMeters: 0,
            primaryElapsedSeconds: nil,
            comparisonElapsedSeconds: nil,
            elapsedTimeDeltaSeconds: nil,
            primaryPaceSecondsPerKm: nil,
            comparisonPaceSecondsPerKm: nil,
            paceDeltaSecondsPerKm: nil
        )

        #expect(metrics.primaryElapsedFormatted == "--:--")
        #expect(metrics.comparisonElapsedFormatted == "--:--")
        #expect(metrics.timeDeltaFormatted == "N/A")
        #expect(metrics.primaryPaceFormatted == "--:-- /km")
        #expect(metrics.comparisonPaceFormatted == "--:-- /km")
        #expect(metrics.paceDeltaFormatted == "N/A")
    }

    @Test func testSplitDeltaFormattingEvenSplit() {
        let primary = createSampleWorkout(distance: 5000, pace: 300)
        let comparison = createSampleWorkout(distance: 5000, pace: 300) // Same pace
        let splits = service.compareSplits(primary: primary, comparison: comparison)

        // With same pace, delta should show "even"
        for split in splits {
            #expect(split.formattedPaceDelta == "0:00 /km even")
            #expect(split.winner == .tie)
        }
    }

    @Test func testComparisonResultLabels() {
        #expect(ComparisonResult.primary.label == "Primary run faster")
        #expect(ComparisonResult.comparison.label == "Comparison run faster")
        #expect(ComparisonResult.tie.label == "About the same")
        #expect(ComparisonResult.unavailable.label == "N/A")
    }

    // MARK: - Helpers

    private func loadFixture(_ path: String) throws -> RunWorkout {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayCore
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent(path)
        return try JSONWorkoutImporter().importWorkout(from: url)
    }

    private func createShortWorkout() -> RunWorkout {
        let points = (0..<5).map { i in
            RoutePoint(
                timestamp: Date(),
                latitude: 37.7749 + Double(i) * 0.001,
                longitude: -122.4194,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(i) * 50,
                elapsedSeconds: Double(i) * 15
            )
        }
        return RunWorkout(routePoints: points)
    }

    private func recordedLap(
        index: Int,
        distance: Double,
        activeSeconds: Double,
        trigger: RecordedLapTrigger
    ) -> RecordedLap {
        RecordedLap(
            lapIndex: index,
            source: .fit,
            trigger: trigger,
            startElapsedSeconds: 0,
            endElapsedSeconds: activeSeconds,
            startDistanceMeters: 0,
            endDistanceMeters: distance,
            elapsedSeconds: activeSeconds,
            activeSeconds: activeSeconds,
            movingSeconds: activeSeconds
        )
    }

    private func createPauseComparisonWorkout(pauseSeconds: Double) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(
                timestamp: start,
                latitude: 1,
                longitude: 1,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(180),
                latitude: 1.006,
                longitude: 1,
                distanceFromStartMeters: 600,
                elapsedSeconds: 180,
                routeSegmentIndex: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(180 + pauseSeconds),
                latitude: 1.006,
                longitude: 1,
                distanceFromStartMeters: 600,
                elapsedSeconds: 180 + pauseSeconds,
                routeSegmentIndex: 1
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(300 + pauseSeconds),
                latitude: 1.01,
                longitude: 1,
                distanceFromStartMeters: 1_000,
                elapsedSeconds: 300 + pauseSeconds,
                routeSegmentIndex: 1
            )
        ]
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }

    private func createTrafficLightComparisonWorkout(includesStop: Bool) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let distances: [Double]
        if includesStop {
            distances = [0, 15, 30, 45, 60, 75, 75, 75, 75, 75, 75, 75, 90, 105, 120]
        } else {
            distances = (0...14).map { Double($0) * 120 / 14 }
        }
        let points = distances.enumerated().map { index, distance in
            RoutePoint(
                timestamp: start.addingTimeInterval(Double(index) * 5),
                latitude: 1 + distance / 111_000,
                longitude: 1,
                distanceFromStartMeters: distance,
                elapsedSeconds: Double(index) * 5
            )
        }
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)
        return workout
    }
}

/// A straight 50-point run at an even pace, analysed.
private func createSampleWorkout(
    distance: Double,
    pace: Double,
    includeHR: Bool = true,
    includeElevation: Bool = true
) -> RunWorkout {
    let count = 50
    let startDate = Date()
    var points: [RoutePoint] = []

    for i in 0..<count {
        let fraction = Double(i) / Double(count - 1)
        let dist = fraction * distance
        let time = dist * pace / 1000

        points.append(RoutePoint(
            timestamp: startDate.addingTimeInterval(time),
            latitude: 37.7749 + fraction * 0.01,
            longitude: -122.4194,
            altitudeMeters: includeElevation ? 10 + fraction * 30 : nil,
            distanceFromStartMeters: dist,
            elapsedSeconds: time,
            heartRateBPM: includeHR ? 120 + fraction * 40 : nil
        ))
    }

    var workout = RunWorkout(
        metadata: WorkoutMetadata(name: "Test Run", activityType: "running"),
        source: .json,
        routePoints: points
    )

    let analyzer = WorkoutAnalyzer()
    analyzer.analyze(&workout)
    return workout
}

@Suite struct WorkoutComparisonServiceCaseTests {
    enum EdgeRoute: Sendable, CustomTestStringConvertible {
        case empty
        case onePoint

        var testDescription: String {
            switch self {
            case .empty: "testEmptyRouteDoesNotCrash"
            case .onePoint: "testOnePointRouteDoesNotCrash"
            }
        }
    }

    @Test(arguments: [EdgeRoute.empty, .onePoint])
    func emptyAndOnePointRoutesWarnWithoutCrashing(_ route: EdgeRoute) {
        let service = WorkoutComparisonService()
        switch route {
        case .empty:
            let summary = service.compare(
                primary: RunWorkout(routePoints: []),
                comparison: RunWorkout(routePoints: [])
            )
            #expect(summary.primaryPointCount == 0)
            #expect(summary.comparisonPointCount == 0)
            #expect(summary.warnings.contains(.differentDistances))
            #expect(summary.warnings.contains(.insufficientOverlap))
            #expect(summary.warnings.contains(.tooFewPoints))
        case .onePoint:
            let points = [
                RoutePoint(timestamp: Date(), latitude: 37.7749, longitude: -122.4194,
                           altitudeMeters: 10, distanceFromStartMeters: 0, elapsedSeconds: 0)
            ]
            let summary = service.compare(
                primary: RunWorkout(routePoints: points),
                comparison: createSampleWorkout(distance: 5000, pace: 300)
            )
            #expect(summary.primaryPointCount == 1)
            #expect(summary.warnings.contains(.differentDistances))
            #expect(summary.warnings.contains(.insufficientOverlap))
            #expect(summary.warnings.contains(.tooFewPoints))
        }
    }

    struct DistanceRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let distance: Double
        /// The expected selected distance, for a row that checks it.
        let expectedSelectedDistance: Double?
        let primaryElapsed: Double
        let comparisonElapsed: Double
        let timeDelta: Double
        /// The value a missing metric is replaced with before the comparison.
        let missingValue: Double
        let accuracy: Double
    }

    // Elapsed = distance * pace / 1000; the primary is shorter by the difference.
    @Test(arguments: [
        DistanceRow(
            testDescription: "testMetricsAtDistanceStart", distance: 0, expectedSelectedDistance: 0,
            primaryElapsed: 0, comparisonElapsed: 0, timeDelta: 0, missingValue: -1, accuracy: 1
        ),
        // At 2.5 km: 2500 * 300 / 1000 = 750 s and 2500 * 330 / 1000 = 825 s.
        DistanceRow(
            testDescription: "testMetricsAtDistanceMidpoint", distance: 2500, expectedSelectedDistance: nil,
            primaryElapsed: 750, comparisonElapsed: 825, timeDelta: -75, missingValue: 0, accuracy: 10
        ),
        // At 5 km: 1500 s and 1650 s.
        DistanceRow(
            testDescription: "testMetricsAtDistanceEnd", distance: 5000, expectedSelectedDistance: nil,
            primaryElapsed: 1500, comparisonElapsed: 1650, timeDelta: -150, missingValue: 0, accuracy: 10
        ),
    ])
    func metricsAtDistanceElapsedAndDelta(_ row: DistanceRow) {
        let primary = createSampleWorkout(distance: 5000, pace: 300) // 5:00/km
        let comparison = createSampleWorkout(distance: 5000, pace: 330) // 5:30/km

        let metrics = WorkoutComparisonService().metricsAtDistance(
            row.distance, primary: primary, comparison: comparison
        )

        if let expectedSelectedDistance = row.expectedSelectedDistance {
            #expect(abs(metrics.selectedDistanceMeters - expectedSelectedDistance) <= 0.1)
        }
        #expect(abs((metrics.primaryElapsedSeconds ?? row.missingValue) - row.primaryElapsed) <= row.accuracy)
        #expect(abs((metrics.comparisonElapsedSeconds ?? row.missingValue) - row.comparisonElapsed) <= row.accuracy)
        #expect(abs((metrics.elapsedTimeDeltaSeconds ?? row.missingValue) - row.timeDelta) <= row.accuracy)
    }

    enum RouteLengths: Sendable, CustomTestStringConvertible {
        case clampsToShorterRoute
        case noInfiniteValues

        var testDescription: String {
            switch self {
            case .clampsToShorterRoute: "testMetricSeriesVeryDifferentRouteLengths"
            case .noInfiniteValues: "testMetricSeriesVeryDifferentRouteLengthsNoInfiniteValues"
            }
        }
    }

    @Test(arguments: [RouteLengths.clampsToShorterRoute, .noInfiniteValues])
    func metricSeriesVeryDifferentRouteLengths(_ lengths: RouteLengths) {
        let service = WorkoutComparisonService()
        switch lengths {
        case .clampsToShorterRoute:
            let primary = createSampleWorkout(distance: 20000, pace: 300)
            let comparison = createSampleWorkout(distance: 3000, pace: 330)
            let metrics = service.compareMetricsOverDistance(primary: primary, comparison: comparison)

            #expect(!metrics.isEmpty)
            // Should clamp to shorter route (3000m)
            if let last = metrics.last {
                #expect(last.distanceMeters <= 3100)
            }
            // All pace values should be finite or nil
            for point in metrics {
                if let p = point.primaryPace {
                    #expect(p.isFinite, "Primary pace must be finite at \(point.distanceMeters)m")
                    #expect(p > 0, "Primary pace must be positive")
                }
                if let p = point.comparisonPace {
                    #expect(p.isFinite, "Comparison pace must be finite at \(point.distanceMeters)m")
                    #expect(p > 0, "Comparison pace must be positive")
                }
                if let delta = point.paceDelta {
                    #expect(delta.isFinite, "Pace delta must be finite at \(point.distanceMeters)m")
                }
            }
        case .noInfiniteValues:
            let primary = createSampleWorkout(distance: 15000, pace: 280)
            let comparison = createSampleWorkout(distance: 2000, pace: 350)
            let metrics = service.compareMetricsOverDistance(primary: primary, comparison: comparison)

            for point in metrics {
                #expect(!point.distanceMeters.isInfinite, "Distance must not be infinite")
                #expect(!point.distanceMeters.isNaN, "Distance must not be NaN")
                #expect(!point.distanceKm.isInfinite, "DistanceKm must not be infinite")
                if let d = point.paceDelta {
                    #expect(d.isFinite, "Pace delta must be finite at \(point.distanceKm) km")
                }
            }
        }
    }
}
