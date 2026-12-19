import XCTest
@testable import RunPlayCore

final class AccessibilitySummaryTests: XCTestCase {

    func testRouteSummaryWithoutGPS() {
        let summary = RouteAccessibilitySummary.make(routePoints: [])
        XCTAssertEqual(summary.spokenSummary, "No GPS route available.")
    }

    func testRouteSummaryIncludesSegmentsAndReplay() {
        let points = samplePoints(count: 10, segments: 2)
        let summary = RouteAccessibilitySummary.make(
            routePoints: points,
            currentDistanceMeters: 50,
            colorModeName: "Pace",
            coverageFraction: 0.8
        )
        let spoken = summary.spokenSummary
        XCTAssertTrue(spoken.contains("Colour mode Pace"))
        XCTAssertTrue(spoken.contains("2 disconnected route sections"))
        XCTAssertTrue(spoken.contains("Replay position"))
        XCTAssertTrue(spoken.contains("80 percent"))
    }

    func testComparisonSummaryUsesTextualIdentity() {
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
        XCTAssertTrue(spoken.contains("Primary P: Morning"))
        XCTAssertTrue(spoken.contains("Comparison C: Evening"))
        XCTAssertTrue(spoken.contains("Different distances"))
        XCTAssertFalse(spoken.lowercased().contains("blue"))
        XCTAssertFalse(spoken.lowercased().contains("orange"))
    }

    func testComparisonSummaryIncludesRouteAwareFields() {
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
        XCTAssertTrue(spoken.contains("Alignment mode Route-Aware"))
        XCTAssertTrue(spoken.contains("Route alignment Good"))
        XCTAssertTrue(spoken.contains("Matched distance"))
        XCTAssertTrue(spoken.contains("Coverage 94 percent primary, 91 percent comparison"))
        XCTAssertTrue(spoken.contains("Matched positions 12 metres apart"))
    }

    func testHeatmapSummary() {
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
        XCTAssertTrue(spoken.contains("12 runs"))
        XCTAssertTrue(spoken.contains("Maximum overlap 4"))
        XCTAssertTrue(spoken.contains("increased"))
        XCTAssertTrue(spoken.contains("Minimum 2 runs"))
    }

    // The singular forms are the Core String Catalog's English plural
    // variants (#205). The catalog is built on macOS only (Package.swift), so
    // on Linux every count-bearing key reads as its plural English source
    // text. The test is compiled out there rather than skipped: an XCTSkip
    // reason outside the Linux gate's allowlist fails that gate.
    #if canImport(Darwin)
    func testHeatmapSummaryPluralisesEachCount() {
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
        XCTAssertTrue(one.contains("1 run included."), one)
        XCTAssertTrue(one.contains("Maximum overlap 1 run."), one)
        XCTAssertTrue(one.contains("Minimum 1 run per cell."), one)

        let two = spoken(2)
        XCTAssertTrue(two.contains("2 runs included."), two)
        XCTAssertTrue(two.contains("Maximum overlap 2 runs."), two)
        XCTAssertTrue(two.contains("Minimum 2 runs per cell."), two)
    }

    func testHeatmapSummaryCountsAreTranslatedInChinese() {
        let count = 1
        let expected: [(Locale, [String])] = [
            (Locale(identifier: "zh-Hans"), ["包含 1 次跑步。", "最多重叠 1 次跑步。", "每个网格至少 1 次跑步。"]),
            (Locale(identifier: "zh-Hant"), ["包含 1 次跑步。", "最多重疊 1 次跑步。", "每個網格至少 1 次跑步。"])
        ]
        for (locale, sentences) in expected {
            XCTAssertEqual(
                [
                    coreLocalized("\(count) runs included.", locale: locale),
                    coreLocalized("Maximum overlap \(count) runs.", locale: locale),
                    coreLocalized("Minimum \(count) runs per cell.", locale: locale)
                ],
                sentences,
                locale.identifier
            )
        }
    }
    #endif

    func testTagMixedStateWording() {
        XCTAssertEqual(TagSelectionAccessibilityState.unchecked.spokenValue, "Unchecked")
        XCTAssertEqual(TagSelectionAccessibilityState.checked.spokenValue, "Checked")
        XCTAssertEqual(TagSelectionAccessibilityState.mixed.spokenValue, "Mixed")
    }

    func testChartModelMissingData() {
        let model = ChartAccessibilityModel.make(
            metricName: "Heart Rate",
            unit: "bpm",
            values: [],
            seriesIDs: [],
            currentValue: nil,
            totalDistanceMeters: 5000
        )
        XCTAssertTrue(model.spokenSummary.contains("No data available"))
        XCTAssertTrue(model.series.missingData)
        // No series: the gap count stays at zero, not minus one.
        XCTAssertEqual(model.gapCount, 0)
    }

    func testChartModelSummaryAndGaps() {
        let model = ChartAccessibilityModel.make(
            metricName: "Active Pace",
            unit: "s/km",
            values: [300, 310, 290, 305],
            seriesIDs: [1, 1, 2, 2],
            currentValue: 300,
            totalDistanceMeters: 5000
        )
        XCTAssertEqual(model.yAxisUnit, "s/km")
        XCTAssertEqual(model.series.seriesCount, 2)
        XCTAssertEqual(model.gapCount, 1)
        XCTAssertFalse(model.series.missingData)
        XCTAssertEqual(model.series.minimum, 290)
        XCTAssertEqual(model.series.maximum, 310)
        // One gap: the catalog says "1 recording gap breaks the series." on
        // Darwin; Linux has no catalog and keeps the plural English key.
        XCTAssertTrue(model.spokenSummary.contains("recording gap"))
        XCTAssertTrue(model.spokenSummary.contains("Average"))
    }

    func testChartModelIgnoresNonFiniteValues() {
        let model = ChartAccessibilityModel.make(
            metricName: "Elevation",
            unit: "m",
            values: [10, .nan, .infinity, 20],
            seriesIDs: [1, 1, 1, 1],
            currentValue: .nan,
            totalDistanceMeters: 1000
        )
        XCTAssertEqual(model.series.pointCount, 2)
        XCTAssertEqual(model.series.minimum, 10)
        XCTAssertEqual(model.series.maximum, 20)
        XCTAssertNil(model.series.currentValue)
    }

    /// A rest day and an unknown-load day integrate identically but must not
    /// read identically: one is a measured zero, the other an unmeasured one.
    func testDayPhraseSeparatesRestDaysFromUnknownLoadDays() {
        let rest = TrainingLoadChartAccessibilitySummary.dayPhrase(
            contribution: .restDay,
            load: 0,
            estimatedLoad: false,
            ctl: 30,
            atl: 22,
            tsb: 8
        )
        XCTAssertTrue(rest.contains("Rest day"))
        XCTAssertFalse(rest.contains("No heart-rate load"))

        let unknown = TrainingLoadChartAccessibilitySummary.dayPhrase(
            contribution: .noHRData,
            load: 0,
            estimatedLoad: false,
            ctl: 30,
            atl: 22,
            tsb: 8
        )
        XCTAssertTrue(unknown.contains("No heart-rate load, modelled as rest"))
        XCTAssertTrue(unknown.contains("fitness 30"))
        XCTAssertNotEqual(rest, unknown)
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
