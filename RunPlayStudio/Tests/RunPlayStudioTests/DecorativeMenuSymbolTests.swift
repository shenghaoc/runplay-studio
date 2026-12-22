import CoreGraphics
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The drawn menu icons show their symbol. What VoiceOver reads for the menus
/// is checked on the running app by `MenuAccessibilityTests`.
@Suite struct DecorativeMenuSymbolTests {

    @Test(arguments: [MapReferenceView.routeColorSymbolName, PersonalHeatmapView.routeFilterSymbolName])
    func testTheSymbolIsDrawnWithoutClipping(systemName: String) throws {
        let bounds = try inkBounds(of: systemName)
        let ink = try #require(bounds, "nothing was drawn")
        #expect(ink.minX > 0 && ink.minY > 0 && ink.maxX < 18 * scale && ink.maxY < 16 * scale, "\(ink)")
    }

    @Test func testAnUnknownSymbolDrawsNothing() throws {
        #expect(try inkBounds(of: "not.a.real.symbol.name") == nil)
    }

    private let scale: CGFloat = 4

    /// The pixels the icon covers, or `nil` when it is blank.
    private func inkBounds(of systemName: String) throws -> CGRect? {
        let renderer = ImageRenderer(content: DecorativeMenuSymbol.image(systemName: systemName))
        renderer.scale = scale
        let image = try #require(renderer.cgImage)
        let width = image.width
        let height = image.height
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let alpha = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var bounds: CGRect?
        for row in 0..<height {
            for column in 0..<width where alpha[row * width + column] > 8 {
                let pixel = CGRect(x: column, y: row, width: 1, height: 1)
                bounds = bounds?.union(pixel) ?? pixel
            }
        }
        return bounds
    }
}
