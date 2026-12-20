import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import RunPlayCore

/// The bitmap that both offline video renderers draw into.
///
/// The format is the H.264 writer's input: 32-bit BGRA, premultiplied alpha
/// first, sRGB. The workout and comparison renderers, the encoder and the
/// poster image must all agree on it, so it is written once here.
enum VideoFrameBitmap {
    /// Allocates a BGRA pixel buffer for a poster or test image.
    static func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        guard width > 0, height > 0 else {
            throw WorkoutVideoExportError.frameRenderingFailed("Invalid image size")
        }
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        // CoreVideo returns the new buffer through a C out-parameter.
        let status = unsafe CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw WorkoutVideoExportError.pixelBufferAllocationFailed
        }
        return buffer
    }

    /// Locks `pixelBuffer` for writing, wraps it in an antialiased context and
    /// calls `draw` with the context and the frame bounds. The buffer stays
    /// locked until `draw` returns.
    static func draw(
        into pixelBuffer: CVPixelBuffer,
        _ draw: (CGContext, CGRect) throws -> Void
    ) throws {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let lockResult = CVPixelBufferLockBaseAddress(pixelBuffer, [])
        guard lockResult == kCVReturnSuccess else {
            throw WorkoutVideoExportError.frameRenderingFailed("Could not lock pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        // CoreGraphics draws straight into the locked CVPixelBuffer's raw memory.
        guard let baseAddress = unsafe CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw WorkoutVideoExportError.frameRenderingFailed("Pixel buffer has no base address")
        }
        guard let context = try unsafe context(
            data: baseAddress,
            width: width,
            height: height,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer)
        ) else {
            throw WorkoutVideoExportError.frameRenderingFailed("Could not create graphics context")
        }

        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        context.interpolationQuality = .high
        try draw(context, CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// Copies a rendered pixel buffer into a `CGImage`.
    static func makeImage(from pixelBuffer: CVPixelBuffer) throws -> CGImage {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let lock = CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        guard lock == kCVReturnSuccess else {
            throw WorkoutVideoExportError.frameRenderingFailed("Could not lock buffer for image")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        // CoreGraphics reads the locked CVPixelBuffer's raw memory into the image.
        guard let base = unsafe CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw WorkoutVideoExportError.frameRenderingFailed("Missing base address")
        }
        guard let context = try unsafe context(
            data: base,
            width: width,
            height: height,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer)
        ), let image = context.makeImage() else {
            throw WorkoutVideoExportError.frameRenderingFailed("Could not create CGImage from buffer")
        }
        return image
    }

    private static func context(
        data: UnsafeMutableRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) throws -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw WorkoutVideoExportError.frameRenderingFailed(
                "Could not create the sRGB color space"
            )
        }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        // A bitmap context over caller-owned memory takes a raw pointer.
        return unsafe CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }
}

/// The HUD colours that the workout and comparison videos share. Each
/// renderer adds only its marker colours.
struct VideoHUDPalette {
    let background: NSColor
    let panelBackground: NSColor
    let primaryText: NSColor
    let secondaryText: NSColor
    let progressTrack: NSColor
    let progressFill: NSColor

    init(appearance: PNGSummaryExportAppearance) {
        switch appearance {
        case .light:
            background = NSColor(calibratedWhite: 0.92, alpha: 1)
            panelBackground = NSColor(calibratedWhite: 1.0, alpha: 0.88)
            primaryText = NSColor(calibratedWhite: 0.08, alpha: 1)
            secondaryText = NSColor(calibratedWhite: 0.28, alpha: 1)
            progressTrack = NSColor(calibratedWhite: 0.75, alpha: 0.9)
            progressFill = NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1)
        case .dark:
            background = NSColor(calibratedWhite: 0.08, alpha: 1)
            panelBackground = NSColor(calibratedWhite: 0.12, alpha: 0.88)
            primaryText = NSColor(calibratedWhite: 0.96, alpha: 1)
            secondaryText = NSColor(calibratedWhite: 0.72, alpha: 1)
            progressTrack = NSColor(calibratedWhite: 0.35, alpha: 0.9)
            progressFill = NSColor(calibratedRed: 0.4, green: 0.72, blue: 1.0, alpha: 1)
        }
    }
}

/// HUD drawing that the workout and comparison videos share.
enum VideoHUDDrawing {
    static func drawMap(_ map: CGImage, in context: CGContext, bounds: CGRect) {
        context.saveGState()
        context.draw(map, in: bounds)
        context.restoreGState()
    }

    static func fillRoundedPanel(
        _ rect: CGRect,
        in context: CGContext,
        color: NSColor,
        radius: CGFloat
    ) {
        context.saveGState()
        let path = CGMutablePath()
        path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.restoreGState()
    }

    /// The progress bar along the bottom margin and its caption under it.
    static func drawProgress(
        _ progressValue: Double,
        caption: String,
        locale: Locale?,
        in context: CGContext,
        bounds: CGRect,
        palette: VideoHUDPalette,
        captionMaxWidth: CGFloat
    ) {
        let margin: CGFloat = 28
        let barHeight: CGFloat = 10
        let labelHeight: CGFloat = 22
        let barY = margin + labelHeight + 6
        let barWidth = bounds.width - margin * 2
        let trackRect = CGRect(x: margin, y: barY, width: barWidth, height: barHeight)

        context.saveGState()
        let trackPath = CGMutablePath()
        trackPath.addRoundedRect(in: trackRect, cornerWidth: 5, cornerHeight: 5)
        context.addPath(trackPath)
        context.setFillColor(palette.progressTrack.cgColor)
        context.fillPath()

        let progress = CGFloat(min(1, max(0, progressValue)))
        if progress > 0 {
            let fillWidth = max(barHeight, barWidth * progress)
            let fillRect = CGRect(x: margin, y: barY, width: fillWidth, height: barHeight)
            let fillPath = CGMutablePath()
            fillPath.addRoundedRect(in: fillRect, cornerWidth: 5, cornerHeight: 5)
            context.addPath(fillPath)
            context.setFillColor(palette.progressFill.cgColor)
            context.fillPath()
        }
        context.restoreGState()

        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        VideoHUDText.draw(
            caption,
            font: font,
            color: palette.primaryText,
            language: VideoHUDText.languageTag(for: locale),
            at: CGPoint(x: margin, y: margin),
            maxWidth: captionMaxWidth,
            in: context
        )
    }
}
