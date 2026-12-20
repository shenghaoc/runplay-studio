import AppKit
import ImageIO
@testable import RunPlayStudio
import RunPlayCore
import SwiftUI
import Testing

@MainActor
@Suite struct PNGExportRendererTests {
    @Test func testDarkAndLightBothExactSizeAndDiffer() throws {
        let model = ExportSummaryCardModel(workout: sampleWorkout(), segments: [])
        let light = try PNGExportRenderer.renderPNG(
            from: ExportSummaryCardView(
                presentation: ExportSummaryCardPresentation(
                    model: model, mapImage: nil, routeLegend: nil,
                    appearance: .light, layout: .metricsOnly
                )
            ),
            appearance: .light
        )
        let dark = try PNGExportRenderer.renderPNG(
            from: ExportSummaryCardView(
                presentation: ExportSummaryCardPresentation(
                    model: model, mapImage: nil, routeLegend: nil,
                    appearance: .dark, layout: .metricsOnly
                )
            ),
            appearance: .dark
        )
        let lightSize = try #require(PNGExportRenderer.pngPixelSize(of: light))
        let darkSize = try #require(PNGExportRenderer.pngPixelSize(of: dark))
        #expect(lightSize.width == 1_200)
        #expect(lightSize.height == 1_600)
        #expect(darkSize.width == 1_200)
        #expect(darkSize.height == 1_600)
        #expect(light != dark)
        #expect(Array(light.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    @Test func testRepeatedRendersAreIdentical() throws {
        let model = ExportSummaryCardModel(workout: sampleWorkout(), segments: [])
        let view = ExportSummaryCardView(model: model)
        let renders = try (0..<4).map { _ in
            try PNGExportRenderer.renderPNG(from: view, appearance: .light)
        }
        for render in renders.dropFirst() {
            #expect(render == renders[0])
        }
    }

    /// A pixel-sized canvas with a non-unit scale must draw the wrapped
    /// point-sized view scaled to fill it, not leave an unscaled quadrant black.
    @Test func testNonUnitScaleFillsThePixelSizedCanvas() throws {
        let size = 100
        let data = try PNGExportRenderer.renderPNG(
            from: Rectangle().fill(Color(.sRGB, red: 1, green: 0, blue: 0)),
            pixelSize: CGSize(width: size, height: size),
            scale: 2,
            appearance: .light
        )
        let pixels = try rgbaPixels(data)
        for (x, y) in [(2, 2), (size - 3, 2), (2, size - 3), (size - 3, size - 3)] {
            let offset = (y * size + x) * 4
            #expect(pixels[offset] > 200, "red at (\(x), \(y))")
            #expect(pixels[offset + 1] < 50, "green at (\(x), \(y))")
            #expect(pixels[offset + 2] < 50, "blue at (\(x), \(y))")
        }
    }

    private func rgbaPixels(_ data: Data) throws -> [UInt8] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(
                image,
                in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
            )
        }
        return pixels
    }

    @Test func testInvalidScaleThrowsDescriptiveError() {
        let view = Rectangle().fill(Color.red).frame(width: 100, height: 100)
        let error = #expect(throws: (any Error).self) {
            try PNGExportRenderer.renderPNG(
                from: view,
                pixelSize: CGSize(width: 1_200, height: 1_600),
                scale: 0,
                appearance: .light
            )
        }
        if let error {
            let message = (error as? ExportError)?.errorDescription ?? "\(error)"
            #expect(message.contains("Invalid") || message.contains("Rendering"), Comment(rawValue: message))
        }
    }

    @Test func testEncodePNGHasNoGPSMetadataKeys() throws {
        let model = ExportSummaryCardModel(workout: sampleWorkout(), segments: [])
        let data = try PNGExportRenderer.renderPNG(
            from: ExportSummaryCardView(model: model),
            appearance: .light
        )
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            Issue.record("Could not read PNG properties")
            return
        }
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let keys = props.keys.map { String(describing: $0) }.joined(separator: ",")
        #expect(!keys.lowercased().contains("gps"))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.alphaInfo == .noneSkipLast)
    }

    @Test func testMetricsOnlyExportIsExactly1200x1600() async throws {
        let result = try await PNGExportService.exportSummaryPNG(
            workout: sampleWorkout(),
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            )
        )
        let size = try #require(PNGExportRenderer.pngPixelSize(of: result.data))
        #expect(size.width == 1_200)
        #expect(size.height == 1_600)
        #expect(result.format == .png)
        #expect(result.filename.hasSuffix(".png"))
    }

    private func sampleWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        points.reserveCapacity(20)
        for i in 0..<20 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 5),
                    latitude: 37.77 + index * 0.0001,
                    longitude: -122.42 + index * 0.0001,
                    altitudeMeters: 10,
                    distanceFromStartMeters: index * 10,
                    elapsedSeconds: index * 5
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Renderer Test Run", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: 190,
                totalElapsedSeconds: 95,
                averagePaceSecondsPerKilometer: 500
            )
        )
    }
}
