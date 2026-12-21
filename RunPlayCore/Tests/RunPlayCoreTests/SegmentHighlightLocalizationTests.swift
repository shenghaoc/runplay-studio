import Foundation
import Testing
@testable import RunPlayCore

/// Segment titles and subtitles are stored in English with the workout (and
/// written to the segments CSV); display text is rebuilt in the app's
/// language from the stored type, pace, and elevation change.
@Suite struct SegmentHighlightLocalizationTests {
    private func highlight(
        _ type: SegmentType,
        title: String? = nil,
        subtitle: String = "stored",
        pace: Double? = nil,
        elevation: Double? = nil
    ) -> SegmentHighlight {
        SegmentHighlight(
            type: type,
            title: title ?? type.canonicalTitle,
            subtitle: subtitle,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            startElapsedSeconds: 0,
            endElapsedSeconds: 300,
            durationSeconds: 300,
            distanceMeters: 1_000,
            paceSecondsPerKilometer: pace,
            elevationDeltaMeters: elevation,
            sourcePointRange: 0..<2
        )
    }

    @Test func testCanonicalTitlesAreTheStoredEnglishNames() {
        #expect(SegmentType.fastest400m.canonicalTitle == "Fastest 400m")
        #expect(SegmentType.fastest1km.canonicalTitle == "Fastest Kilometer")
        #expect(SegmentType.slowest1km.canonicalTitle == "Slowest Kilometer")
        #expect(SegmentType.biggestClimb.canonicalTitle == "Biggest Climb")
        #expect(SegmentType.biggestDescent.canonicalTitle == "Biggest Descent")
    }

    @Test func testCustomSegmentsKeepTheirStoredText() {
        let custom = highlight(.custom, title: "Hill repeats", subtitle: "x4")
        #expect(custom.displayTitle() == "Hill repeats")
        #expect(custom.displaySubtitle() == "x4")
    }

    @Test func testDetectedSegmentsFallBackToStoredSubtitleWithoutNumbers() {
        #expect(highlight(.fastest1km, subtitle: "4:00 /km").displaySubtitle() == "4:00 /km")
        #expect(highlight(.biggestClimb, subtitle: "12 m ↑").displaySubtitle() == "12 m ↑")
    }

    @Test func testEnglishDisplayMatchesStoredText() {
        let english = Locale(identifier: "en_US")
        let fastest = highlight(.fastest1km, pace: 240)
        #expect(fastest.displayTitle(locale: english) == "Fastest Kilometer")
        #expect(fastest.displaySubtitle(locale: english) == "4:00 /km")

        let climb = highlight(.biggestClimb, elevation: 42.4)
        #expect(climb.displaySubtitle(locale: english) == "42 m ↑")
        let descent = highlight(.biggestDescent, elevation: -18)
        #expect(descent.displaySubtitle(locale: english) == "18 m ↓")
    }

    @Test func testChineseDisplayIsRebuiltFromStoredNumbers() {
        let simplified = Locale(identifier: "zh-Hans_CN")
        let traditional = Locale(identifier: "zh-Hant_TW")
        let fastest = highlight(.fastest1km, pace: 240)
        #expect(fastest.displayTitle(locale: simplified) == "最快 1 公里")
        #expect(fastest.displayTitle(locale: traditional) == "最快 1 公里")
        #expect(fastest.displaySubtitle(locale: simplified) == "4:00 /公里")
        #expect(highlight(.biggestClimb).displayTitle(locale: simplified) == "最大爬升")
        #expect(highlight(.biggestClimb).displayTitle(locale: traditional) == "最大爬升")
        let climb = highlight(.biggestClimb, elevation: 42)
        #expect(climb.displaySubtitle(locale: simplified).hasSuffix("米 ↑"))
        #expect(climb.displaySubtitle(locale: traditional).hasSuffix("公尺 ↑"))
    }
}
