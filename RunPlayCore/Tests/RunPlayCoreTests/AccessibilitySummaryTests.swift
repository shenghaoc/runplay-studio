import Foundation
import Testing
@testable import RunPlayCore

@Suite struct AccessibilitySummaryTests {

    @Test func testRouteSummaryWithoutGPS() {
        let summary = RouteAccessibilitySummary.make(routePoints: [])
        #expect(summary.spokenSummary == "No GPS route available.")
    }

    @Test func testRouteSummaryIncludesSegmentsAndReplay() {
        let points = samplePoints(count: 10, segments: 2)
        let summary = RouteAccessibilitySummary.make(
            routePoints: points,
            currentDistanceMeters: 50,
            colorModeName: "Pace",
            coverageFraction: 0.8
        )
        let spoken = summary.spokenSummary
        #expect(spoken.contains("Colour mode Pace"))
        #expect(spoken.contains("2 disconnected route sections"))
        #expect(spoken.contains("Replay position"))
        #expect(spoken.contains("80 percent"))
    }

    @Test func testComparisonSummaryUsesTextualIdentity() {
        let summary = ComparisonAccessibilitySummary(
            primaryName: "Morning",
            comparisonName: "Evening",
            commonDistanceMeters: 5000,
            selectedDistanceMeters: 2500,
            primaryTimeLabel: "12:00",
            comparisonTimeLabel: "12:30",
            deltaLabel: "+0:30",
            warnings: ["Different distances"]
        )
        let spoken = summary.spokenSummary
        #expect(spoken.contains("Primary P: Morning"))
        #expect(spoken.contains("Comparison C: Evening"))
        #expect(spoken.contains("Different distances"))
        #expect(!spoken.lowercased().contains("blue"))
        #expect(!spoken.lowercased().contains("orange"))
    }

    @Test func testComparisonSummaryIncludesRouteAwareFields() {
        let summary = ComparisonAccessibilitySummary(
            primaryName: "Morning",
            comparisonName: "Evening",
            commonDistanceMeters: 5000,
            selectedDistanceMeters: 2500,
            alignmentModeName: "Route-Aware",
            routeAlignmentQualityName: "Good",
            matchedDistanceMeters: 4_700,
            primaryCoverageFraction: 0.94,
            comparisonCoverageFraction: 0.91,
            alignedProgressMeters: 2_400,
            mappedPrimaryDistanceMeters: 2_520,
            mappedComparisonDistanceMeters: 2_470,
            spatialSeparationMeters: 12
        )
        let spoken = summary.spokenSummary
        #expect(spoken.contains("Alignment mode Route-Aware"))
        #expect(spoken.contains("Route alignment Good"))
        #expect(spoken.contains("Matched distance"))
        #expect(spoken.contains("Coverage 94 percent primary, 91 percent comparison"))
        #expect(spoken.contains("Matched positions 12 metres apart"))
    }

    @Test func testHeatmapSummary() {
        let summary = HeatmapAccessibilitySummary(
            includedRunCount: 12,
            totalDistanceMeters: 42_000,
            maximumOverlap: 4,
            requestedCellSizeMeters: 25,
            effectiveCellSizeMeters: 50,
            dateFilterDescription: "Last 30 Days",
            minimumRepeatCount: 2
        )
        let spoken = summary.spokenSummary
        #expect(spoken.contains("12 runs"))
        #expect(spoken.contains("Maximum overlap 4"))
        #expect(spoken.contains("increased"))
        #expect(spoken.contains("Minimum 2 runs"))
    }

    // The singular forms are the Core String Catalog's English plural
    // variants (#205).
    @Test func testHeatmapSummaryPluralisesEachCount() {
        func spoken(_ count: Int) -> String {
            HeatmapAccessibilitySummary(
                includedRunCount: count,
                totalDistanceMeters: 5_000,
                maximumOverlap: count,
                requestedCellSizeMeters: 25,
                effectiveCellSizeMeters: 25,
                dateFilterDescription: "All Time",
                minimumRepeatCount: count
            ).spokenSummary
        }

        let one = spoken(1)
        #expect(one.contains("1 run included."), Comment(rawValue: one))
        #expect(one.contains("Maximum overlap 1 run."), Comment(rawValue: one))
        #expect(one.contains("Minimum 1 run per cell."), Comment(rawValue: one))

        let two = spoken(2)
        #expect(two.contains("2 runs included."), Comment(rawValue: two))
        #expect(two.contains("Maximum overlap 2 runs."), Comment(rawValue: two))
        #expect(two.contains("Minimum 2 runs per cell."), Comment(rawValue: two))
    }

    @Test func testHeatmapSummaryCountsAreTranslatedInChinese() {
        let count = 1
        let expected: [(Locale, [String])] = [
            (Locale(identifier: "zh-Hans"), ["包含 1 次跑步。", "最多重叠 1 次跑步。", "每个网格至少 1 次跑步。"]),
            (Locale(identifier: "zh-Hant"), ["包含 1 次跑步。", "最多重疊 1 次跑步。", "每個網格至少 1 次跑步。"])
        ]
        for (locale, sentences) in expected {
            #expect(
                [
                    coreLocalized("\(count) runs included.", locale: locale),
                    coreLocalized("Maximum overlap \(count) runs.", locale: locale),
                    coreLocalized("Minimum \(count) runs per cell.", locale: locale)
                ] == sentences,
                Comment(rawValue: locale.identifier)
            )
        }
    }

    @Test func testTagMixedStateWording() {
        #expect(TagSelectionAccessibilityState.unchecked.spokenValue == "Unchecked")
        #expect(TagSelectionAccessibilityState.checked.spokenValue == "Checked")
        #expect(TagSelectionAccessibilityState.mixed.spokenValue == "Mixed")
    }

    @Test func testChartModelMissingData() {
        let model = ChartAccessibilityModel.make(
            metricName: "Heart Rate",
            unit: "bpm",
            values: [],
            seriesIDs: [],
            currentValue: nil,
            totalDistanceMeters: 5000
        )
        #expect(model.spokenSummary.contains("No data available"))
        #expect(model.series.missingData)
        // No series: the gap count stays at zero, not minus one.
        #expect(model.gapCount == 0)
    }

    @Test func testChartModelSummaryAndGaps() {
        let model = ChartAccessibilityModel.make(
            metricName: "Active Pace",
            unit: "s/km",
            values: [300, 310, 290, 305],
            seriesIDs: [1, 1, 2, 2],
            currentValue: 300,
            totalDistanceMeters: 5000
        )
        #expect(model.yAxisUnit == "s/km")
        #expect(model.series.seriesCount == 2)
        #expect(model.gapCount == 1)
        #expect(!model.series.missingData)
        #expect(model.series.minimum == 290)
        #expect(model.series.maximum == 310)
        // One gap: the catalog says "1 recording gap breaks the series.".
        #expect(model.spokenSummary.contains("recording gap"))
        #expect(model.spokenSummary.contains("Average"))
    }

    @Test func testChartModelIgnoresNonFiniteValues() {
        let model = ChartAccessibilityModel.make(
            metricName: "Elevation",
            unit: "m",
            values: [10, .nan, .infinity, 20],
            seriesIDs: [1, 1, 1, 1],
            currentValue: .nan,
            totalDistanceMeters: 1000
        )
        #expect(model.series.pointCount == 2)
        #expect(model.series.minimum == 10)
        #expect(model.series.maximum == 20)
        #expect(model.series.currentValue == nil)
    }

    /// A rest day and an unknown-load day integrate identically but must not
    /// read identically: one is a measured zero, the other an unmeasured one.
    @Test func testDayPhraseSeparatesRestDaysFromUnknownLoadDays() {
        let rest = TrainingLoadChartAccessibilitySummary.dayPhrase(
            contribution: .restDay,
            load: 0,
            estimatedLoad: false,
            ctl: 30,
            atl: 22,
            tsb: 8
        )
        #expect(rest.contains("Rest day"))
        #expect(!rest.contains("No heart-rate load"))

        let unknown = TrainingLoadChartAccessibilitySummary.dayPhrase(
            contribution: .noHRData,
            load: 0,
            estimatedLoad: false,
            ctl: 30,
            atl: 22,
            tsb: 8
        )
        #expect(unknown.contains("No heart-rate load, modelled as rest"))
        #expect(unknown.contains("fitness 30"))
        #expect(rest != unknown)
    }

    private func samplePoints(count: Int, segments: Int) -> [RoutePoint] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map { index in
            RoutePoint(
                timestamp: start.addingTimeInterval(Double(index)),
                latitude: 37.7 + Double(index) * 0.0001,
                longitude: -122.4,
                altitudeMeters: 10,
                distanceFromStartMeters: Double(index) * 10,
                elapsedSeconds: Double(index),
                speedMetersPerSecond: 3,
                heartRateBPM: 140,
                routeSegmentIndex: min(segments - 1, index / max(1, count / segments))
            )
        }
    }
}
