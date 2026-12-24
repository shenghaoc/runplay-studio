import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ChartAccessibilityTests {

    @Test func testElevationHeartRateAndSpeed() {
        // One series with data. The unit does not change what `make` builds,
        // so one metric stands for elevation, heart rate and speed.
        let model = ChartAccessibilityModel.make(
            metricName: "Elevation",
            unit: "m",
            values: [12.0, 18.0, 15.0],
            seriesIDs: [1, 1, 1],
            currentValue: 18.0,
            totalDistanceMeters: 2000
        )
        #expect(model.title == "Elevation chart")
        #expect(model.series.unit == "m")
        #expect(!model.series.missingData)
        #expect(model.series.average == 15.0)
    }

    @Test func testReplayValueUpdatePreservesCachedAggregates() {
        let base = ChartAccessibilityModel.make(
            metricName: "Speed",
            unit: "m/s",
            values: [1, 2, 3],
            seriesIDs: [1, 1, 1],
            currentValue: nil,
            totalDistanceMeters: 1_000
        )

        let updated = base.updatingCurrentValue(2.5)

        #expect(updated.series.minimum == base.series.minimum)
        #expect(updated.series.maximum == base.series.maximum)
        #expect(updated.series.average == base.series.average)
        #expect(updated.series.currentValue == 2.5)
    }

    @Test func testBoundedRepresentationDoesNotRequirePerPointElements() {
        // The pure model holds aggregate facts only; UI downsampling is separate.
        let values = (0..<10_000).map { Double($0 % 50) }
        let model = ChartAccessibilityModel.make(
            metricName: "Elevation",
            unit: "m",
            values: values,
            seriesIDs: Array(repeating: 1, count: values.count),
            currentValue: 10,
            totalDistanceMeters: 20_000
        )
        #expect(model.series.pointCount == 10_000)
        #expect(model.spokenSummary.count < 500)
    }

    // A VoiceOver user hears the descriptor's Range/Average on the same
    // screen a sighted user reads Max Power in the Power & Running Dynamics
    // panel. The panel shows raw max; the chart line is smoothed, so
    // aggregating the smoothed series contradicts the panel. Passing the
    // raw series through `aggregatesFromValues` pins the descriptor to the
    // raw extremes while the plot keeps its smoothed shape.
    @Test func testAggregatesFromValuesOverrideMinMaxAverageWhilePlotStructureIsUnchanged() {
        let smoothedPlotSeries: [Double] = [400, 500, 600, 685.20, 660, 500, 400]
        let rawSameShape: [Double] = [400, 520, 640, 704, 700, 500, 400]
        let seriesIDs = Array(repeating: 1, count: smoothedPlotSeries.count)

        let smoothedOnly = ChartAccessibilityModel.make(
            metricName: "Power",
            unit: "W",
            values: smoothedPlotSeries,
            seriesIDs: seriesIDs,
            currentValue: nil,
            totalDistanceMeters: 3_000
        )
        #expect(smoothedOnly.series.maximum == 685.20)
        #expect(smoothedOnly.spokenSummary.contains("to 685 W"))

        let overridden = ChartAccessibilityModel.make(
            metricName: "Power",
            unit: "W",
            values: smoothedPlotSeries,
            seriesIDs: seriesIDs,
            currentValue: nil,
            totalDistanceMeters: 3_000,
            aggregatesFromValues: rawSameShape
        )
        #expect(overridden.series.minimum == 400)
        #expect(overridden.series.maximum == 704)
        #expect(overridden.series.average == rawSameShape.reduce(0, +) / Double(rawSameShape.count))
        #expect(overridden.spokenSummary.contains("Range 400 W to 704 W"))
        // Plot structure stays anchored to `values`: pointCount/gapCount come
        // from the smoothed series, not the override.
        #expect(overridden.series.pointCount == smoothedPlotSeries.count)
        #expect(overridden.series.seriesCount == 1)
        #expect(overridden.gapCount == 0)
    }

    // The readout shows power in whole watts, so the spoken value does too.
    @Test func testPowerIsSpokenInWholeWatts() {
        let model = ChartAccessibilityModel.make(
            metricName: "Power",
            unit: "W",
            values: [200.6, 204.4],
            seriesIDs: [1, 1],
            currentValue: 200.6,
            totalDistanceMeters: 1_000
        )
        #expect(model.spokenSummary.contains("At current replay position 201 W."))
    }

    @Test func testAggregatesFromValuesEmptyKeepsSeriesMissingFromValues() {
        // If the override happens to be empty (all invalid), the descriptor
        // should still report missing rather than fall back to the smoothed
        // series' aggregates — an empty raw series is the honest state.
        let smoothedPlotSeries: [Double] = [300, 320, 310]
        let model = ChartAccessibilityModel.make(
            metricName: "Power",
            unit: "W",
            values: smoothedPlotSeries,
            seriesIDs: [1, 1, 1],
            currentValue: nil,
            totalDistanceMeters: 1_500,
            aggregatesFromValues: []
        )
        #expect(model.series.minimum == nil)
        #expect(model.series.maximum == nil)
        #expect(model.series.average == nil)
        #expect(!model.series.missingData) // plot still has data
    }
}
