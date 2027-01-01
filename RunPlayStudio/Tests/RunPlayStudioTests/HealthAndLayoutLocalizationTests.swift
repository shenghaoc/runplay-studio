import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Keys from the import screen, the route-less run text and the File menu,
/// with their Simplified and Traditional Chinese translations.
private nonisolated enum HealthTranslationRows {
    static let all: [(key: String.LocalizationValue, hans: String, hant: String)] = [
        ("Possible duplicates", "疑似重复", "疑似重複"),
        ("Import Cancelled", "导入已取消", "匯入已取消"),
        ("Import Apple Health Export…", "导入 Apple 健康导出文件…", "匯入 Apple 健康匯出檔案…"),
        ("Import from Garmin Connect…", "从 Garmin Connect 导入…", "從 Garmin Connect 匯入…"),
        ("No GPS route", "无 GPS 路线", "無 GPS 路線"),
    ]
}

@Suite struct HealthAndLayoutLocalizationTests {
    private let english = Locale(identifier: "en_US")
    private let simplified = Locale(identifier: "zh-Hans_CN")
    private let traditional = Locale(identifier: "zh-Hant_TW")

    // MARK: - Health sentences

    /// A count on the import screen picks its English plural form and reads
    /// as one Chinese sentence.
    @Test func testReportSentencesPickTheirPluralFormAndTranslate() {
        #expect(
            studioLocalized("\(1) runs were already in your library.", locale: english) == "1 run was already in your library."
        )
        #expect(
            studioLocalized("\(2) runs were already in your library.", locale: english) == "2 runs were already in your library."
        )
        #expect(
            studioLocalized("\(2) runs were already in your library.", locale: simplified) == "2 次跑步已在你的资料库中。"
        )
        #expect(
            studioLocalized("\(2) runs were already in your library.", locale: traditional) == "2 次跑步已在你的資料庫中。"
        )
        #expect(studioLocalized("\(1) new runs", locale: english) == "1 new run")
        #expect(studioLocalized("\(4) new runs", locale: simplified) == "4 次新跑步")
        #expect(
            studioLocalized("Importing \(2) of \(4)…", locale: traditional) == "正在匯入第 2 項，共 4 項…"
        )
        #expect(
            studioLocalized("\(1) readings over \("3 minutes").", locale: english) == "1 reading over 3 minutes."
        )
        #expect(
            studioLocalized("\(4) readings over \("3 minutes").", locale: traditional) == "4 個讀數，時長 3 minutes。"
        )
    }

    /// Import screen titles, row labels and the route-less notices all
    /// resolve in both scripts, not just the keys the catalog check can see.
    @Test(arguments: HealthTranslationRows.all)
    func testHealthAndRouteLessTextIsTranslated(
        key: String.LocalizationValue, hans: String, hant: String
    ) {
        let simplified = Locale(identifier: "zh-Hans_CN")
        let traditional = Locale(identifier: "zh-Hant_TW")
        #expect(studioLocalized(key, locale: simplified) == hans)
        #expect(studioLocalized(key, locale: traditional) == hant)
    }

    // MARK: - Layouts that size to content

    /// At the default 1200 pt window the Splits table has 896 pt (measured from
    /// the table's frame). Columns sized for English would clip the last one in
    /// another language; sized to each language's headers and values, all fit.
    @Test func testSplitsTableFitsTheDefaultWindowInEveryLanguage() {
        let splits = (1...8).map { index in
            RunSplit(
                splitIndex: index,
                distanceMeters: 1_000,
                elapsedSeconds: 305,
                paceSecondsPerKilometer: 305,
                averageHeartRateBPM: 152,
                averagePowerWatts: 250,
                elevationGainMeters: 23.4,
                startDistanceMeters: Double(index - 1) * 1_000,
                endDistanceMeters: Double(index) * 1_000
            )
        }
        let columns = SplitTableColumn.visibleColumns(showsPower: false, showsGradeAdjustedPace: false)
        for locale in [english, simplified, traditional] {
            let widths = SplitTableColumnWidths.measure(splits: splits, columns: columns, locale: locale)
            #expect(
                widths.tableWidth(columns: columns) <= 896,
                "\(locale.identifier): the Splits table needs \(widths.tableWidth(columns: columns)) pt"
            )
            for column in columns {
                let header = TextMeasure.width(
                    of: SplitTableColumnWidths.title(of: column, locale: locale),
                    font: SplitTableColumnWidths.headerFont
                )
                #expect(widths.width(column) >= header + SplitTableColumnWidths.headerPadding, "\(locale.identifier) \(column)")
            }
        }
    }

    /// Each column is as wide as what it shows, so a longer header or value
    /// widens its column instead of being cut.
    @Test func testSplitColumnsGrowWithTheirContent() {
        let short = RunSplit(
            splitIndex: 1, distanceMeters: 1_000, elapsedSeconds: 300, paceSecondsPerKilometer: 300,
            startDistanceMeters: 0, endDistanceMeters: 1_000
        )
        let long = RunSplit(
            splitIndex: 1, distanceMeters: 1_000, elapsedSeconds: 36_000_000, paceSecondsPerKilometer: 300,
            startDistanceMeters: 0, endDistanceMeters: 1_000
        )
        let columns = [SplitTableColumn.elapsed]
        let narrow = SplitTableColumnWidths.measure(splits: [short], columns: columns, locale: english)
        let wide = SplitTableColumnWidths.measure(splits: [long], columns: columns, locale: english)
        // "600000:00" is wider than the "Elapsed" header, so the cell sets the width.
        #expect(wide.width(.elapsed) > narrow.width(.elapsed))
        #expect(
            wide.width(.elapsed) == TextMeasure.width(of: long.formattedElapsed, font: SplitTableColumnWidths.cellFont)
                + SplitTableColumnWidths.cellPadding
        )
    }

    /// The Compare tables have fixed columns. They fit each language's headers
    /// and its widest values, and the tables stay a modest share of the pane.
    @Test func testCompareTableColumnsFitEveryLanguage() {
        let headerFont = SplitTableColumnWidths.headerFont
        let cellFont = SplitTableColumnWidths.cellFont
        func header(_ key: String.LocalizationValue, _ locale: Locale) -> CGFloat {
            TextMeasure.width(of: studioLocalized(key, locale: locale), font: headerFont)
                + SplitTableColumnWidths.headerPadding
        }
        func cell(_ text: String) -> CGFloat {
            TextMeasure.width(of: text, font: cellFont) + SplitTableColumnWidths.cellPadding
        }
        #expect(ComparisonTableView.tableWidth <= 440)
        for locale in [english, simplified, traditional] {
            let name = locale.identifier
            let pace = DisplayFormatter.formatPace(3_599, locale: locale)
            #expect(ComparisonTableView.indexWidth >= max(header("km", locale), header("Lap", locale), cell("999")), "\(name)")
            // 12 pt for the coloured dot and its space.
            #expect(ComparisonTableView.selectedWidth >= max(header("Primary", locale) + 12, cell(pace)), "\(name)")
            #expect(ComparisonTableView.comparisonWidth >= max(header("Comparison", locale) + 12, cell(pace)), "\(name)")
            #expect(ComparisonTableView.deltaWidth >= header("Δ Active", locale), "\(name)")
            for seconds in [3_599.0, -3_599, 0] {
                let delta = DisplayFormatter.formatSignedDurationDelta(
                    seconds, suffix: DisplayFormatter.perKilometerSuffix(locale: locale), locale: locale
                )
                // 20 pt for the winner icon and its spacing.
                #expect(
                    ComparisonTableView.deltaWidth >= cell(delta) + 20,
                    "\(name): the delta column is narrower than \"\(delta)\""
                )
            }
        }
    }

    @Test func testAllRunsSourceColumnFitsEverySource() {
        for source in WorkoutSource.allCases {
            let width = TextMeasure.width(of: source.displayName, font: SplitTableColumnWidths.cellFont)
                + SplitTableColumnWidths.cellPadding
            #expect(WorkoutLibraryView.sourceColumnWidth >= width, "\(source.displayName) needs \(width) pt")
        }
    }

    /// The All Runs Date column fits the longest date each language writes, so
    /// "2026年6月25日 下午3:49" is not cut.
    @Test func testAllRunsDateColumnFitsTheLongestDateInEveryLanguage() throws {
        let calendar = Calendar.current
        let font = SplitTableColumnWidths.cellFont
        let width = WorkoutLibraryView.dateColumnWidth
        for locale in [english, simplified, traditional] {
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
            for (month, day, hour) in [(12, 28, 22), (6, 25, 15), (9, 30, 10), (5, 10, 10), (10, 10, 10)] {
                let date = try #require(calendar.date(from: DateComponents(
                    year: 2026, month: month, day: day, hour: hour, minute: 28
                )))
                let text = date.formatted(style)
                #expect(
                    width >= TextMeasure.width(of: text, font: font) + SplitTableColumnWidths.cellPadding,
                    "\(locale.identifier): the Date column is \(width) pt for \"\(text)\""
                )
            }
        }
    }
}
