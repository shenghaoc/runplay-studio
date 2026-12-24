import Foundation
import Accessibility
@testable import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct MetricChartAccessibilityTests {
    /// Points without a reading break the line, but only a new recording
    /// segment is a gap in the recording.
    @Test func testAMissingReadingIsNoRecordingGap() {
        let routePoints = (0..<6).map { index in
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index)),
                latitude: 1.3, longitude: 103.8,
                distanceFromStartMeters: Double(index) * 100,
                elapsedSeconds: Double(index),
                routeSegmentIndex: index < 4 ? 0 : 1
            )
        }
        let points = MetricChartDataBuilder.build(
            routePoints: routePoints, values: [150, nil, 151, 152, 153, 154]
        )
        #expect(Set(points.map(\.seriesID)).count == 3)
        #expect(MetricChartDataBuilder.recordingSegments(of: points, in: routePoints) == [0, 0, 0, 1, 1])
    }

    @Test func testDownsampleRetainsGapBoundariesAndDescriptorSeries() {
        let points = [
            MetricChartDataPoint(id: 0, distanceKm: 0, value: 1, seriesID: 1),
            MetricChartDataPoint(id: 1, distanceKm: 1, value: 2, seriesID: 1),
            MetricChartDataPoint(id: 2, distanceKm: 2, value: 3, seriesID: 2),
            MetricChartDataPoint(id: 3, distanceKm: 3, value: 4, seriesID: 2),
        ]
        let samples = MetricChartAccessibilityBuilder.downsample(
            points,
            maximumSampleCount: 2
        )
        let model = ChartAccessibilityModel.make(
            metricName: "Speed",
            unit: "m/s",
            values: points.map(\.value),
            seriesIDs: points.map(\.seriesID),
            currentValue: nil,
            totalDistanceMeters: 3_000
        )

        #expect(samples.map(\.seriesID) == [1, 1, 2, 2])
        #expect(
            MetricChartDescriptor(
                model: model,
                samples: samples,
                metric: .speed
            ).makeChartDescriptor().series.count == 2
        )
    }

    @Test func testDownsampleRemainsBoundedForOneContinuousSeries() {
        let points = (0..<1_000).map {
            MetricChartDataPoint(
                id: $0,
                distanceKm: Double($0) / 10,
                value: Double($0 % 20),
                seriesID: 1
            )
        }

        let samples = MetricChartAccessibilityBuilder.downsample(points)

        #expect(samples.count <= 82)
        #expect(samples.first?.distanceKm == points.first?.distanceKm)
        #expect(samples.last?.distanceKm == points.last?.distanceKm)
    }

    /// One kilometre at 300 s/km and one at 600 s/km take 900 s: 450 s/km. The
    /// pace of the mean speed would be 400.
    @Test(arguments: [ComparisonAlignmentMode.distance, .routeAware])
    func comparisonChartsSpeakTheAveragePaceOverDistance(mode: ComparisonAlignmentMode) {
        let samples = (0..<20).map { (distance: Double($0) * 100 + 50, pace: $0 < 10 ? 300.0 : 600.0) }
        let view = ComparisonChartView(
            metrics: samples.map {
                ComparisonMetricPoint(
                    distanceMeters: $0.distance, primaryPace: $0.pace, comparisonPace: $0.pace, paceDelta: 0,
                    primaryElevation: nil, comparisonElevation: nil, primaryHR: nil, comparisonHR: nil
                )
            },
            alignedMetrics: samples.map {
                AlignedComparisonMetricPoint(
                    alignedProgressMeters: $0.distance, primaryDistanceMeters: $0.distance,
                    comparisonDistanceMeters: $0.distance, primaryPace: $0.pace, comparisonPace: $0.pace,
                    paceDelta: 0, spatialSeparationMeters: 0, blockIndex: 0
                )
            },
            alignmentMode: mode,
            isRouteAwareReady: true,
            primaryName: "A",
            comparisonName: "B"
        )
        #expect(view.chartAccessibilityModel.series.average == 450)
    }

    /// One kilometre at 300 s/km with a point every 10 m, then one at 600 s/km
    /// with a point every 100 m. The run's pace is 450 s/km, but most of the
    /// charted values are 300.
    @MainActor
    @Test func theChartSpeaksTheHeadersPaceAndSpeed() throws {
        let distances = Array(stride(from: 0.0, through: 1_000, by: 10))
            + Array(stride(from: 1_100.0, through: 2_000, by: 100))
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var workout = RunWorkout(routePoints: distances.map { distance in
            let seconds = min(distance, 1_000) * 0.3 + max(0, distance - 1_000) * 0.6
            return RoutePoint(
                timestamp: start.addingTimeInterval(seconds),
                latitude: 1 + distance / 111_000,
                longitude: 103,
                distanceFromStartMeters: distance,
                elapsedSeconds: seconds
            )
        })
        WorkoutAnalyzer().analyze(&workout)
        let context = WorkoutAnalysisContext(workout: workout)
        let view = MetricsChartView(
            routePoints: workout.routePoints,
            smoothedSpeed: context.smoothedSpeed, summary: workout.summary
        )

        let pace = view.accessibilityBaseModel(
            for: .pace, values: context.smoothedSpeed.paces.compactMap(\.self), seriesIDs: [1]
        )
        #expect(pace.series.average == workout.summary.averagePaceSecondsPerKilometer)
        #expect(try abs(#require(pace.series.average) - 450) < 1)
        // The header's text without its "/km" is in the spoken summary.
        let shown = DisplayFormatter.formatPaceShort(workout.summary.averagePaceSecondsPerKilometer)
        #expect(workout.summary.formattedPace.hasPrefix(shown))
        #expect(pace.spokenSummary.contains(shown), Comment(rawValue: pace.spokenSummary))

        let speed = view.accessibilityBaseModel(
            for: .speed, values: context.smoothedSpeed.speeds.compactMap(\.self), seriesIDs: [1]
        )
        #expect(speed.series.average == workout.summary.averageSpeedMetersPerSecond)
    }

    @Test func aSummaryWithoutPaceOrSpeedGivesNoAverage() {
        #expect(MetricsChartView.MetricType.pace.average(in: RunSummary()) == nil)
        #expect(MetricsChartView.MetricType.speed.average(in: RunSummary()) == nil)
    }
}
