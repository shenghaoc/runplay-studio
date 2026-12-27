import RunPlayTestSupport
import CoreGraphics
import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite struct WorkoutVideoFrameRendererTests {
    /// Frames at the video and poster sizes, in both appearances: each panel
    /// is composited unscaled at its place, and nothing covers the footer row,
    /// which carries the Apple Maps credit.
    @Test func testPanelsAreCompositedUnscaledWithTheFooterLast() throws {
        let rows: [(policy: WorkoutVideoExportPolicy, appearance: PNGSummaryExportAppearance,
                    progress: Double)] = [
            (.production, .light, 0),
            (.production, .dark, 0.5),
            (.poster, .light, 1),
            (.poster, .dark, 0.5)
        ]
        for row in rows {
            let size = CGSize(width: row.policy.width, height: row.policy.height)
            let panels = try SolidVideoPanelRenderer.panels(frameSize: size)
            let image = try WorkoutVideoFrameRenderer().renderImage(
                frame: makeModel(progress: row.progress, marker: nil, appearance: row.appearance),
                staticMap: try blankMap(width: row.policy.width, height: row.policy.height),
                panels: panels,
                width: row.policy.width,
                height: row.policy.height,
                mapSize: size
            )
            let pixels = try VideoFramePixels(image)
            let message = Comment(rawValue: "\(row.policy.width)×\(row.policy.height) \(row.appearance)")
            let footer = SolidVideoPanelRenderer.footerFrame(frameSize: size)
            #expect(pixels.region(footer).allSatisfy { $0 == SolidVideoPanelRenderer.footerPixel }, message)
            // One pixel outside the row is map or progress bar, never the footer.
            let around = pixels.region(footer.insetBy(dx: -1, dy: -1))
            #expect(
                around.filter { $0 == SolidVideoPanelRenderer.footerPixel }.count
                    == Int(footer.width * footer.height),
                message
            )
            let header = CGRect(
                x: 28, y: size.height - 28 - CGFloat(panels.header.height),
                width: CGFloat(panels.header.width), height: CGFloat(panels.header.height)
            )
            #expect(pixels.region(header).allSatisfy { $0 == SolidVideoPanelRenderer.headerPixel }, message)
            let metrics = CGRect(
                x: 28, y: 80, width: CGFloat(panels.metrics.width), height: CGFloat(panels.metrics.height)
            )
            #expect(pixels.region(metrics).allSatisfy { $0 == SolidVideoPanelRenderer.metricsPixel }, message)
        }
    }

    @Test func testProgressBarAndMarkerFollowTheFrame() throws {
        let size = CGSize(width: 960, height: 540)
        let panels = try SolidVideoPanelRenderer.panels(frameSize: size)
        func render(progress: Double, marker: CGPoint?) throws -> VideoFramePixels {
            try VideoFramePixels(WorkoutVideoFrameRenderer().renderImage(
                frame: makeModel(progress: progress, marker: marker),
                staticMap: try blankMap(width: 960, height: 540),
                panels: panels,
                width: 960,
                height: 540,
                mapSize: size
            ))
        }
        let empty = try render(progress: 0, marker: nil)
        let full = try render(progress: 1, marker: CGPoint(x: 700, y: 300))
        let map = empty.pixel(x: 946, y: 526)
        // The bar's far end: track when empty, fill when full.
        #expect(empty.pixel(x: 900, y: 61) != map)
        #expect(full.pixel(x: 900, y: 61) != empty.pixel(x: 900, y: 61))
        #expect(empty.pixel(x: 700, y: 300) == map)
        #expect(full.pixel(x: 700, y: 300) != map)
    }

    /// The static map is synthetic, so two renders of one frame must match
    /// exactly.
    @Test func testRenderingIsDeterministic() throws {
        let policy = WorkoutVideoExportPolicy.poster
        let size = CGSize(width: policy.width, height: policy.height)
        let map = try blankMap(width: policy.width, height: policy.height)
        let renderer = WorkoutVideoFrameRenderer()
        for appearance in PNGSummaryExportAppearance.allCases {
            let model = makeModel(progress: 0.5, marker: CGPoint(x: 300, y: 200), appearance: appearance)
            let renders = try (0..<2).map { _ in
                try renderer.renderImage(
                    frame: model,
                    staticMap: map,
                    panels: try SolidVideoPanelRenderer.panels(frameSize: size),
                    width: policy.width,
                    height: policy.height,
                    mapSize: size
                )
            }
            if let (message, _) = ImageSnapshotStrategy.videoFrame.diffing.diffV2(
                renders[0].snapshotImage,
                renders[1].snapshotImage
            ) {
                Issue.record("\(appearance): \(message)")
            }
        }
    }

    /// WCAG AA for normal text (4.5:1) for the credit, whatever the map shows
    /// through the translucent panel colour: checked over a black and a white
    /// basemap.
    @Test(arguments: PNGSummaryExportAppearance.allCases, [0.0, 1.0])
    func testCreditColoursAreLegibleOverAnyMap(
        appearance: PNGSummaryExportAppearance, underlay: Double
    ) throws {
        let palette = VideoHUDPalette(appearance: appearance)
        let text = try sRGBComponents(palette.secondaryText)
        let background = try sRGBComponents(palette.panelBackground)
        let composited = (0..<3).map { channel in
            background.alpha * background.rgb[channel] + (1 - background.alpha) * underlay
        }
        let ratio = contrastRatio(text.rgb, composited)
        #expect(
            ratio >= 4.5,
            "\(appearance) credit over a \(underlay == 0 ? "black" : "white") map: \(ratio):1"
        )
    }

    // MARK: - Helpers

    private func sRGBComponents(_ color: CGColor) throws -> (rgb: [Double], alpha: Double) {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let converted = try #require(color.converted(to: sRGB, intent: .defaultIntent, options: nil))
        let components = try #require(converted.components).map(Double.init)
        return (Array(components.prefix(3)), components[3])
    }

    private func contrastRatio(_ first: [Double], _ second: [Double]) -> Double {
        let lighter = max(relativeLuminance(first), relativeLuminance(second))
        let darker = min(relativeLuminance(first), relativeLuminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func relativeLuminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.040_45 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func makeModel(
        progress: Double,
        marker: CGPoint?,
        appearance: PNGSummaryExportAppearance = .light
    ) -> WorkoutVideoFrameModel {
        WorkoutVideoFrameModel(
            frameIndex: Int(progress * 9),
            frameCount: 10,
            sourceElapsedSeconds: progress * 100,
            sourceTotalElapsedSeconds: 100,
            progress: progress,
            workoutTitle: "Renderer Test",
            workoutDateText: "January 1, 2024",
            markerPixel: marker,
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
            stateLabel: "Running",
            appearance: appearance,
            routeColorMode: .solid
        )
    }

    private func blankMap(width: Int, height: Int) throws -> CGImage {
        try VideoFramePixels.solidImage(width: width, height: height, pixel: 0xFF33_664D)
    }
}

// MARK: - Panels without UI

/// Solid blocks in place of the app's SwiftUI text panels, which RunPlayCore
/// cannot draw. Counts the frames it is asked for.
final class SolidVideoPanelRenderer: WorkoutVideoPanelRendering {
    static let headerPixel: UInt32 = 0xFFFF_0000
    static let metricsPixel: UInt32 = 0xFF00_00FF
    static let footerPixel: UInt32 = 0xFFFF_00FF

    private let requests = Mutex(0)
    var requestCount: Int { requests.withLock { $0 } }

    func panels(for frame: WorkoutVideoFrameModel, frameSize: CGSize) async throws -> WorkoutVideoPanels {
        requests.withLock { $0 += 1 }
        return try Self.panels(frameSize: frameSize)
    }

    static func panels(frameSize: CGSize) throws -> WorkoutVideoPanels {
        let footer = footerFrame(frameSize: frameSize)
        return WorkoutVideoPanels(
            header: try VideoFramePixels.solidImage(width: 120, height: 78, pixel: headerPixel),
            metrics: try VideoFramePixels.solidImage(width: 120, height: 60, pixel: metricsPixel),
            footer: try VideoFramePixels.solidImage(
                width: Int(footer.width), height: Int(footer.height), pixel: footerPixel
            )
        )
    }

    /// Where the renderer puts the footer row (bottom-left origin).
    static func footerFrame(frameSize: CGSize) -> CGRect {
        CGRect(x: 28, y: 22, width: frameSize.width - 56, height: 22)
    }
}

// MARK: - Rendered-frame inspection

/// BGRA pixels of a rendered video frame, addressed in the renderer's
/// bottom-left-origin drawing coordinates.
struct VideoFramePixels {
    let width: Int
    let height: Int
    private let pixels: [UInt32]

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        var pixels = [UInt32](repeating: 0, count: width * height)
        let drawn = try pixels.withUnsafeMutableBytes { buffer in
            let context = try Self.context(data: buffer.baseAddress, width: image.width, height: image.height)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        #expect(drawn)
        self.pixels = pixels
    }

    /// The pixel covering drawing-space point (`x` + 0.5, `y` + 0.5).
    func pixel(x: Int, y: Int) -> UInt32 {
        pixels[(height - 1 - y) * width + x]
    }

    /// Rows of `rect` (whole pixels, drawing space) from top to bottom.
    func region(_ rect: CGRect) -> [UInt32] {
        var region: [UInt32] = []
        region.reserveCapacity(Int(rect.width * rect.height))
        for y in stride(from: Int(rect.maxY) - 1, through: Int(rect.minY), by: -1) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                region.append(pixel(x: x, y: y))
            }
        }
        return region
    }

    /// An image of one opaque `pixel` value (0xAARRGGBB, sRGB).
    static func solidImage(width: Int, height: Int, pixel: UInt32) throws -> CGImage {
        let context = try context(data: nil, width: width, height: height)
        context.setFillColor(CGColor(
            srgbRed: CGFloat((pixel >> 16) & 0xFF) / 255,
            green: CGFloat((pixel >> 8) & 0xFF) / 255,
            blue: CGFloat(pixel & 0xFF) / 255,
            alpha: 1
        ))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private static func context(data: UnsafeMutableRawPointer?, width: Int, height: Int) throws -> CGContext {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
    }
}
