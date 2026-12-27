import CoreGraphics
import Foundation
import Testing
@testable import RunPlayStudio
@testable import RunPlayCore

/// The Route Replay text panels, drawn with SwiftUI.
@MainActor
@Suite struct VideoPanelRendererTests {
    private static let english = Locale(identifier: "en_US")
    private static let simplified = Locale(identifier: "zh-Hans_CN")
    private static let traditional = Locale(identifier: "zh-Hant_TW")
    private static let videoSize = CGSize(width: 1920, height: 1080)

    /// The footer is as wide as the progress bar and ends in the Apple Maps
    /// credit, sized to its text in the export's language.
    @Test(arguments: PNGSummaryExportAppearance.allCases)
    func testEveryFooterEndsInTheCreditInItsLanguage(appearance: PNGSummaryExportAppearance) throws {
        let renderer = VideoPanelRenderer()
        var creditWidths: [Int] = []
        for locale in [Self.english, Self.simplified, Self.traditional] {
            for progress in [0.0, 0.5, 1.0] {
                let footer = try renderer.panels(
                    for: Self.model(progress: progress, appearance: appearance, locale: locale),
                    frameSize: Self.videoSize
                ).footer
                #expect(footer.width == 1920 - 56)
                #expect(footer.height == 22)
                let width = try Self.creditWidth(in: footer)
                // Wider than its padding, so it holds text.
                #expect(width > 60, "\(locale.identifier) at \(progress)")
                if progress == 0 { creditWidths.append(width) }
            }
        }
        #expect(creditWidths[0] != creditWidths[1], "the credit is sized to the English text in Chinese")
    }

    /// A caption that does not fit is cut; the credit keeps its place and size.
    @Test func testALongCaptionIsCutBeforeTheCredit() throws {
        let renderer = VideoPanelRenderer()
        let model = Self.model(progress: 0.5)
        let wide = try renderer.panels(for: model, frameSize: Self.videoSize).footer
        let narrow = try renderer.panels(for: model, frameSize: CGSize(width: 320, height: 180)).footer
        #expect(narrow.width == 320 - 56)
        let credit = try Self.creditWidth(in: wide)
        #expect(try Self.creditWidth(in: narrow) == credit)
        #expect(
            try Self.pixels(of: narrow, trailingColumns: credit) == Self.pixels(of: wide, trailingColumns: credit)
        )
    }

    @Test func testAPanelIsDrawnAgainOnlyWhenItsTextChanges() throws {
        let renderer = VideoPanelRenderer()
        let first = try renderer.panels(for: Self.model(progress: 0.25), frameSize: Self.videoSize)
        let same = try renderer.panels(for: Self.model(progress: 0.25), frameSize: Self.videoSize)
        #expect(same.header === first.header)
        #expect(same.metrics === first.metrics)
        #expect(same.footer === first.footer)

        let later = try renderer.panels(for: Self.model(progress: 0.75), frameSize: Self.videoSize)
        #expect(later.header === first.header)
        #expect(later.metrics !== first.metrics)
        #expect(later.footer !== first.footer)
    }

    /// The same Han characters take the Simplified or the Traditional font:
    /// the title is one string in both.
    /// A panel that cannot be drawn fails each time: the image of the frame
    /// before it is not returned in its place.
    @Test func testAPanelThatCannotBeDrawnFailsEveryTime() throws {
        let renderer = VideoPanelRenderer()
        let model = Self.model(progress: 0.5)
        _ = try renderer.panels(for: model, frameSize: Self.videoSize)
        let noWidth = CGSize(width: 0, height: 1080)
        #expect(throws: WorkoutVideoExportError.self) { try renderer.panels(for: model, frameSize: noWidth) }
        #expect(throws: WorkoutVideoExportError.self) { try renderer.panels(for: model, frameSize: noWidth) }
    }

    @Test func testHanCharactersTakeTheLanguagesFont() throws {
        let renderer = VideoPanelRenderer()
        func header(_ locale: Locale) throws -> [UInt32] {
            let image = try renderer.panels(for: Self.model(progress: 0.5, locale: locale), frameSize: Self.videoSize).header
            return try Self.pixels(of: image, trailingColumns: image.width)
        }
        #expect(try header(Self.simplified) != header(Self.traditional))
    }

    /// The metrics panel is no narrower than 320 pixels and no wider than 45%
    /// of the frame, whatever its text.
    @Test func testMetricsPanelKeepsItsWidthLimits() throws {
        let renderer = VideoPanelRenderer()
        let metrics = try renderer.panels(
            for: Self.model(progress: 0.5, state: "Running"), frameSize: Self.videoSize
        ).metrics
        #expect(metrics.width == 320)
        let long = try renderer.panels(
            for: Self.model(progress: 0.5, state: String(repeating: "Recording Gap ", count: 30)),
            frameSize: Self.videoSize
        ).metrics
        #expect(long.width > 800 && long.width <= 864)
        #expect(long.height == metrics.height)
    }

    // MARK: - Helpers

    /// Width of the opaque run at the footer's trailing end, on its middle row:
    /// the credit's capsule.
    private static func creditWidth(in footer: CGImage) throws -> Int {
        let row = try pixels(of: footer, trailingColumns: footer.width)
            .dropFirst(footer.width * (footer.height / 2)).prefix(footer.width)
        return row.reversed().prefix { $0 >> 24 > 200 }.count
    }

    /// The last `trailingColumns` pixels of every row (0xAARRGGBB), top to bottom.
    private static func pixels(of image: CGImage, trailingColumns: Int) throws -> [UInt32] {
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        try pixels.withUnsafeMutableBytes { buffer in
            let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: sRGB,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (0..<image.height).flatMap { row in
            pixels[(row * image.width + image.width - trailingColumns)..<((row + 1) * image.width)]
        }
    }

    private static func model(
        progress: Double,
        appearance: PNGSummaryExportAppearance = .light,
        locale: Locale = english,
        state: String? = nil
    ) -> WorkoutVideoFrameModel {
        WorkoutVideoFrameModel(
            frameIndex: Int(progress * 9),
            frameCount: 10,
            sourceElapsedSeconds: progress * 100,
            sourceTotalElapsedSeconds: 100,
            progress: progress,
            workoutTitle: "晨跑 · 骨干直道",
            workoutDateText: "2026-10-15",
            markerPixel: nil,
            elapsedSeconds: progress * 100,
            activeSeconds: progress * 90,
            movingSeconds: progress * 80,
            stoppedSeconds: progress * 10,
            distanceMeters: progress * 1_000,
            activePaceSecondsPerKilometer: 300,
            heartRateBPM: 150,
            correctedElevationMeters: 42,
            movementState: .moving,
            isInRecordingGap: false,
            stateLabel: state,
            appearance: appearance,
            routeColorMode: .solid,
            locale: locale
        )
    }
}
