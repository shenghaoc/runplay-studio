import CoreGraphics
import Foundation
import Testing

/// MapKit's label anti-aliasing varies by one shade between identical
/// snapshot renders. Comparisons accept that noise, no more: at most 2
/// levels per channel and at most 5% of pixels differing at all.
enum RenderComparison {
    static let maximumChannelDifference = 2
    static let maximumDifferingPixelFraction = 0.05

    static func assertMatches(
        _ first: CGImage,
        _ second: CGImage,
        _ message: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard first.width == second.width, first.height == second.height else {
            Issue.record(
                Comment(
                    rawValue: "\(message): sizes \(first.width)×\(first.height) and "
                        + "\(second.width)×\(second.height) differ"
                ),
                sourceLocation: sourceLocation
            )
            return
        }
        guard let firstPixels = bgraPixels(first),
              let secondPixels = bgraPixels(second) else {
            Issue.record("\(message): could not read pixels", sourceLocation: sourceLocation)
            return
        }
        assertMatches(firstPixels, secondPixels, message, sourceLocation: sourceLocation)
    }

    static func assertMatches(
        _ first: [UInt32],
        _ second: [UInt32],
        _ message: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard first.count == second.count, !first.isEmpty else {
            Issue.record("\(message): pixel counts \(first.count) and \(second.count) differ", sourceLocation: sourceLocation)
            return
        }
        var differingPixels = 0
        var worstChannelDifference = 0
        for (firstPixel, secondPixel) in zip(first, second) {
            var pixelDiffers = false
            for shift in stride(from: 0, through: 24, by: 8) {
                let delta = abs(
                    Int((firstPixel >> UInt32(shift)) & 0xFF)
                        - Int((secondPixel >> UInt32(shift)) & 0xFF)
                )
                worstChannelDifference = max(worstChannelDifference, delta)
                pixelDiffers = pixelDiffers || delta > 0
            }
            if pixelDiffers { differingPixels += 1 }
        }
        #expect(
            worstChannelDifference <= maximumChannelDifference,
            "\(message): channel difference exceeds \(maximumChannelDifference)",
            sourceLocation: sourceLocation
        )
        let differingFraction = Double(differingPixels) / Double(first.count)
        #expect(
            differingFraction <= maximumDifferingPixelFraction,
            "\(message): \(differingPixels) of \(first.count) pixels differ",
            sourceLocation: sourceLocation
        )
    }

    private static func bgraPixels(_ image: CGImage) -> [UInt32]? {
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress,
                      width: image.width,
                      height: image.height,
                      bitsPerComponent: 8,
                      bytesPerRow: image.width * 4,
                      space: colorSpace,
                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                          | CGImageAlphaInfo.premultipliedFirst.rawValue
                  ) else {
                return false
            }
            context.draw(
                image,
                in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
            )
            return true
        }
        return drawn ? pixels : nil
    }
}