import CoreGraphics
import Foundation
import Testing
@testable import RunPlayCore

/// The text of the MP4 HUD, which the app draws, in the export's language.
@Suite struct VideoHUDLocalizationTests {
    private let simplified = Locale(identifier: "zh-Hans_CN")
    private let traditional = Locale(identifier: "zh-Hant_TW")
    private let english = Locale(identifier: "en_US")

    @Test func testMetricRowsAreTranslated() {
        for locale in [simplified, traditional] {
            let rows = makeModel(locale: locale).metricRows
            for row in rows {
                #expect(
                    row.label.range(of: "[A-Za-z]", options: .regularExpression) == nil,
                    "untranslated HUD label \(row.label) in \(locale.identifier)"
                )
            }
        }
        let english = makeModel(locale: english).metricRows
        #expect(english.first?.label == "Elapsed")
    }

    @Test func testProgressCaptionIsOneTranslatedSentence() {
        #expect(makeModel(locale: english).progressCaption == "Progress 50%  ·  Source 00:50 / 01:40")
        let caption = makeModel(locale: simplified).progressCaption
        #expect(caption.contains("50%"), Comment(rawValue: caption))
        #expect(!caption.contains("Progress"), Comment(rawValue: caption))
    }

    @Test func testMapCreditIsTranslated() {
        #expect(makeModel(locale: english).mapCredit == "Map imagery via Apple Maps")
        #expect(makeModel(locale: simplified).mapCredit == "地图影像来自 Apple 地图")
        #expect(makeModel(locale: traditional).mapCredit == "地圖影像來自 Apple 地圖")
    }

    // MARK: - Helpers

    private func makeModel(locale: Locale) -> WorkoutVideoFrameModel {
        WorkoutVideoFrameModel(
            frameIndex: 5,
            frameCount: 10,
            sourceElapsedSeconds: 50,
            sourceTotalElapsedSeconds: 100,
            progress: 0.5,
            workoutTitle: "晨跑 · 合成测试路线",
            workoutDateText: "2026-10-15",
            markerPixel: CGPoint(x: 320, y: 180),
            elapsedSeconds: 50,
            activeSeconds: 45,
            movingSeconds: 40,
            stoppedSeconds: 5,
            distanceMeters: 500,
            activePaceSecondsPerKilometer: 300,
            heartRateBPM: 150,
            correctedElevationMeters: 42,
            movementState: .moving,
            isInRecordingGap: false,
            stateLabel: nil,
            appearance: .light,
            routeColorMode: .solid,
            locale: locale
        )
    }
}
