import Foundation
import Testing
@testable import RunPlayStudio

/// Plural forms and distinct swatches in the Personal Heatmap legend and
/// statistics sentences (#205).
@Suite struct HeatmapLegendTextTests {

    private let english = Locale(identifier: "en")
    private let simplified = Locale(identifier: "zh-Hans")
    private let traditional = Locale(identifier: "zh-Hant")

    // MARK: - Distinct swatches

    @Test func testLegendShowsOnlyDistinctCounts() {
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 0) == [1])
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 1) == [1])
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 2) == [1, 2])
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 3) == [1, 3])
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 4) == [1, 2, 4])
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 9) == [1, 4, 9])
    }

    // MARK: - Swatch intensity

    @Test func testSingleSwatchUsesTheMapMaximumIntensity() {
        // A maximum of 1 run draws every map cell at full intensity, so the
        // legend's only swatch must match it, not the low value.
        #expect(HeatmapLegendText.swatchCounts(maximumOverlap: 1).count == 1)
        #expect(HeatmapLegendText.swatchIntensity(index: 0, of: 1) == 1.0)
    }

    @Test func testThreeSwatchesUseLowMediumAndHighIntensity() {
        #expect(
            (0..<3).map { HeatmapLegendText.swatchIntensity(index: $0, of: 3) } == [0.15, 0.55, 1.0]
        )
    }

    // MARK: - Legend sentence

    @Test func testLegendSentenceWithOneDistinctCount() {
        #expect(
            HeatmapLegendText.legendAccessibilityLabel(maximumOverlap: 1, locale: english) == "Heatmap legend. Low frequency: 1 run. Color shows how many distinct workouts crossed each cell."
        )
    }

    @Test func testLegendSentenceWithTwoDistinctCounts() {
        #expect(
            HeatmapLegendText.legendAccessibilityLabel(maximumOverlap: 2, locale: english) == "Heatmap legend. Low frequency: 1 run. High: up to 2 runs. Color shows how many distinct workouts crossed each cell."
        )
    }

    @Test func testLegendSentenceWithThreeDistinctCounts() {
        #expect(
            HeatmapLegendText.legendAccessibilityLabel(maximumOverlap: 9, locale: english) == "Heatmap legend. Low frequency: 1 run. Medium: 4 runs. High: up to 9 runs. Color shows how many distinct workouts crossed each cell."
        )
    }

    @Test func testLegendSentenceInChinese() {
        #expect(
            HeatmapLegendText.legendAccessibilityLabel(maximumOverlap: 9, locale: simplified) == "热力图图例。低频率：1 次跑步。中频率：4 次跑步。高频率：最多 9 次跑步。颜色表示经过每个网格的不同运动数量。"
        )
        #expect(
            HeatmapLegendText.legendAccessibilityLabel(maximumOverlap: 9, locale: traditional) == "熱力圖圖例。低頻率：1 次跑步。中頻率：4 次跑步。高頻率：最多 9 次跑步。顏色表示經過每個網格的不同運動數量。"
        )
    }

    // MARK: - Statistics sentence

    @Test func testStatisticsSentenceGivesEachCountItsOwnPlural() {
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 1, distance: "5.0 km", maximumOverlap: 1, cellSizeMeters: 100, locale: english
            ) == "Included 1 run, total distance 5.0 km, maximum overlap 1 run, cell size 100 meters"
        )
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 1, distance: "5.0 km", maximumOverlap: 3, cellSizeMeters: 100, locale: english
            ) == "Included 1 run, total distance 5.0 km, maximum overlap 3 runs, cell size 100 meters"
        )
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 12, distance: "80.0 km", maximumOverlap: 1, cellSizeMeters: 250, locale: english
            ) == "Included 12 runs, total distance 80.0 km, maximum overlap 1 run, cell size 250 meters"
        )
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 12, distance: "80.0 km", maximumOverlap: 7, cellSizeMeters: 250, locale: english
            ) == "Included 12 runs, total distance 80.0 km, maximum overlap 7 runs, cell size 250 meters"
        )
    }

    @Test func testStatisticsSentenceInChinese() {
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 1, distance: "5.0 km", maximumOverlap: 1, cellSizeMeters: 100, locale: simplified
            ) == "已纳入 1 次跑步，总距离 5.0 km，最大重叠 1 次跑步，网格大小 100 米"
        )
        #expect(
            HeatmapLegendText.statisticsAccessibilityLabel(
                included: 12, distance: "80.0 km", maximumOverlap: 7, cellSizeMeters: 250, locale: traditional
            ) == "已納入 12 次跑步，總距離 80.0 km，最大重疊 7 次跑步，網格大小 250 公尺"
        )
    }
}
