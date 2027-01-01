import Foundation
import Testing
@testable import RunPlayCore

/// `DisplayFormatter` takes numbers, separators, and unit symbols from
/// Foundation for the requested locale, and the units Foundation lacks from
/// Core's String Catalog.
///
/// Chinese and German expectations assert the locale's conventions (unit
/// words, decimal separators) rather than whole CLDR strings, whose spacing
/// may change between OS releases.
@Suite struct LocalizedDisplayFormatterTests {
    private let english = Locale(identifier: "en_US")
    private let simplified = Locale(identifier: "zh-Hans_CN")
    private let traditional = Locale(identifier: "zh-Hant_TW")
    private let german = Locale(identifier: "de_DE")

    @Test func testEnglishOutputMatchesTheFixedFormats() {
        #expect(DisplayFormatter.formatDistanceKm(5_432, locale: english) == "5.43 km")
        #expect(DisplayFormatter.formatDistance(500, locale: english) == "500 m")
        #expect(DisplayFormatter.formatDistance(1_500, locale: english) == "1.5 km")
        #expect(DisplayFormatter.formatElevation(12, locale: english) == "12 m")
        #expect(DisplayFormatter.formatElevationDelta(50, locale: english) == "+50 m")
        #expect(DisplayFormatter.formatElevationDelta(-30, locale: english) == "-30 m")
        #expect(DisplayFormatter.formatPace(300, locale: english) == "5:00 /km")
        #expect(DisplayFormatter.formatPace(nil, locale: english) == "--:-- /km")
        #expect(DisplayFormatter.formatHeartRate(145.7, locale: english) == "146 bpm")
        #expect(DisplayFormatter.formatCadence(178, locale: english) == "178 spm")
        #expect(DisplayFormatter.formatPower(250, locale: english) == "250 W")
        // Ties round half away from zero.
        #expect(DisplayFormatter.formatSpeed(1.25, locale: english) == "1.3 m/s")
        #expect(DisplayFormatter.formatGroundContactTime(220, locale: english) == "220 ms")
        #expect(DisplayFormatter.formatVerticalOscillation(8.5, locale: english) == "8.5 mm")
        #expect(DisplayFormatter.formatStepLength(1.2, locale: english) == "1.20 m")
        #expect(DisplayFormatter.formatVerticalRatio(7.5, locale: english) == "7.5%")
        #expect(DisplayFormatter.formatDistanceKm(nil, locale: english) == "--- km")
        #expect(DisplayFormatter.formatElevation(nil, locale: english) == "--- m")
        #expect(DisplayFormatter.formatHeartRate(nil, locale: english) == "--- bpm")
    }

    @Test func testEnglishGroupsLargeValues() {
        #expect(DisplayFormatter.formatElevation(1_234, locale: english) == "1,234 m")
    }

    @Test func testSimplifiedChineseUsesChineseUnitWords() {
        let distance = DisplayFormatter.formatDistanceKm(5_432, locale: simplified)
        #expect(distance.hasPrefix("5.43"), Comment(rawValue: distance))
        #expect(distance.contains("公里"), Comment(rawValue: distance))
        #expect(!distance.contains("km"), Comment(rawValue: distance))

        let elevation = DisplayFormatter.formatElevation(12, locale: simplified)
        #expect(elevation.contains("米"), Comment(rawValue: elevation))

        let pace = DisplayFormatter.formatPace(330, locale: simplified)
        #expect(pace.hasPrefix("5:30 /"), Comment(rawValue: pace))
        #expect(pace.hasSuffix("公里"), Comment(rawValue: pace))

        let missing = DisplayFormatter.formatDistanceKm(nil, locale: simplified)
        #expect(missing.contains("---"), Comment(rawValue: missing))
        #expect(missing.contains("公里"), Comment(rawValue: missing))
    }

    @Test func testTraditionalChineseTaiwanUsesItsOwnLengthUnits() {
        // Taiwan writes metres as 公尺 and millimetres as 公釐.
        #expect(DisplayFormatter.formatElevation(12, locale: traditional).contains("公尺"))
        #expect(DisplayFormatter.formatVerticalOscillation(8.5, locale: traditional).contains("公釐"))
        #expect(DisplayFormatter.formatDistanceKm(5_000, locale: traditional).contains("公里"))
    }

    @Test func testCatalogUnitsResolveInChinese() {
        #expect(DisplayFormatter.formatHeartRate(146, locale: simplified) == "146 次/分")
        #expect(DisplayFormatter.formatCadence(178, locale: simplified) == "178 步/分")
        #expect(DisplayFormatter.formatHeartRate(146, locale: traditional) == "146 次/分")
        #expect(DisplayFormatter.formatCadence(178, locale: traditional) == "178 步/分")
        #expect(DisplayFormatter.formatHeartRate(nil, locale: simplified) == "--- 次/分")
    }

    @Test func testGermanUsesDecimalComma() {
        #expect(DisplayFormatter.formatDistanceKm(5_432, locale: german) == "5,43 km")
        #expect(DisplayFormatter.formatSpeed(1.25, locale: german) == "1,3 m/s")
    }

    @Test func testClockValuesStayLocaleNeutral() {
        // Durations and M:SS paces read the same in every locale.
        #expect(DisplayFormatter.formatDuration(3_725) == "1:02:05")
        #expect(DisplayFormatter.formatPaceShort(330) == "5:30")
        #expect(DisplayFormatter.formatPace(330, locale: german).hasPrefix("5:30 /"))
    }

    @Test func testSignedDeltaWordsAreLocalized() {
        #expect(DisplayFormatter.formatSignedDurationDelta(12, locale: english) == "+0:12 slower")
        #expect(DisplayFormatter.formatSignedDurationDelta(-12, locale: english) == "-0:12 faster")
        #expect(DisplayFormatter.formatSignedDurationDelta(nil, locale: english) == "N/A")
        #expect(
            DisplayFormatter.formatSignedDurationDelta(
                0.2,
                suffix: DisplayFormatter.perKilometerSuffix(locale: english),
                locale: english
            ) == "0:00 /km even"
        )
        #expect(DisplayFormatter.formatSignedDurationDelta(12, locale: simplified) == "+0:12 更慢")
        #expect(DisplayFormatter.formatSignedDurationDelta(-12, locale: traditional) == "-0:12 更快")
    }

    /// Whole minutes round down; decimals round half away from zero.
    @Test func testHoursAndMinutesFollowTheLanguage() {
        let durations = [59, 3_599, 3_600, 4_379]
        func texts(_ locale: Locale) -> [String] {
            durations.map { DisplayFormatter.formatHoursMinutes(Double($0), locale: locale) }
        }
        #expect(texts(english) == ["0 min", "59 min", "1 hr 0 min", "1 hr 12 min"])
        #expect(texts(simplified) == ["0分钟", "59分钟", "1小时0分钟", "1小时12分钟"])
        #expect(texts(traditional) == ["0分鐘", "59分鐘", "1小時0分鐘", "1小時12分鐘"])

        #expect(DisplayFormatter.formatMinutes(90, locale: english) == "90 min")
        // 2.05 and 16.65 minutes are a little less than 123 and 999 seconds.
        #expect(
            [5, 1.25, 2.05, 16.65].map { DisplayFormatter.formatMinutes($0, fractionDigits: 1, locale: english) }
                == ["5.0 min", "1.3 min", "2.1 min", "16.7 min"]
        )
        #expect(DisplayFormatter.formatMinutes(1.25, fractionDigits: 1, locale: simplified) == "1.3分钟")
    }

    @Test func testPerKilometerSuffixFollowsTheLocale() {
        #expect(DisplayFormatter.perKilometerSuffix(locale: english) == "/km")
        #expect(DisplayFormatter.perKilometerSuffix(locale: simplified) == "/公里")
    }

    /// The elevation axis writes metres through the measurement formatter.
    @Test func testElevationAxisUnitFollowsTheLanguage() {
        #expect(DisplayFormatter.formatMeters(50, locale: english) == "50 m")
        #expect(DisplayFormatter.formatMeters(50, locale: simplified) == "50米")
        #expect(DisplayFormatter.formatMeters(50, locale: traditional) == "50公尺")
    }
}
