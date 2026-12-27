import CoreGraphics
import CoreVideo
import Foundation

/// The text of one Route Replay frame, as images in output pixels.
///
/// RunPlayCore has no UI, so the app draws the text with SwiftUI and Core
/// composites the images over the map. `CGImage` is immutable; the unchecked
/// conformance only bridges the SDK's missing Sendable annotation.
public struct WorkoutVideoPanels: @unchecked Sendable {
    /// Title and date, for the top-left corner.
    public let header: CGImage
    /// The label and value rows, above the progress bar.
    public let metrics: CGImage
    /// The progress caption and the Apple Maps credit, in one row as wide as
    /// the progress bar. The basemap is an `MKMapSnapshotter` image, which on
    /// macOS carries no Apple Maps logo or legal text, so every frame and
    /// poster needs this credit.
    public let footer: CGImage

    public init(header: CGImage, metrics: CGImage, footer: CGImage) {
        self.header = header
        self.metrics = metrics
        self.footer = footer
    }
}

/// Draws the text panels of a frame of `frameSize` output pixels.
public protocol WorkoutVideoPanelRendering: Sendable {
    func panels(for frame: WorkoutVideoFrameModel, frameSize: CGSize) async throws -> WorkoutVideoPanels
}

/// Core Graphics renderer for one offline video frame into a BGRA pixel buffer.
///
/// Not main-actor isolated. Does not call MapKit, SwiftUI, or live view state.
public struct WorkoutVideoFrameRenderer: Sendable {
    /// The HUD's outer margin, in output pixels.
    public static let margin: CGFloat = 28

    public init() {}

    /// Draw `frame` into a BGRA `pixelBuffer`: `staticMap`, the marker, the
    /// progress bar and `panels`.
    public func render(
        frame: WorkoutVideoFrameModel,
        staticMap: CGImage,
        panels: WorkoutVideoPanels,
        into pixelBuffer: CVPixelBuffer,
        mapSize: CGSize
    ) throws {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw WorkoutVideoExportError.frameRenderingFailed("Pixel buffer has zero size")
        }

        try VideoFrameBitmap.draw(into: pixelBuffer) { context, bounds in
            let palette = VideoHUDPalette(appearance: frame.appearance)

            // Opaque fill first so incomplete draws never leave transparent frames.
            context.setFillColor(palette.background)
            context.fill(bounds)
            context.draw(staticMap, in: bounds)

            // Moving marker in map pixel space scaled to frame.
            if let marker = frame.markerPixel {
                let scaleX = CGFloat(width) / max(mapSize.width, 1)
                let scaleY = CGFloat(height) / max(mapSize.height, 1)
                let scaled = CGPoint(x: marker.x * scaleX, y: marker.y * scaleY)
                drawMarker(at: scaled, in: context, appearance: frame.appearance)
            }

            let margin = Self.margin
            // Bottom-left origin: the header hangs from the top margin, the
            // metrics panel sits above the progress bar, the footer below it.
            Self.draw(panels.header, at: CGPoint(x: margin, y: bounds.height - margin - CGFloat(panels.header.height)), in: context)
            Self.draw(panels.metrics, at: CGPoint(x: margin, y: margin + 52), in: context)
            drawProgress(frame.progress, in: context, bounds: bounds, palette: palette)
            // Last, so nothing covers the Apple Maps credit.
            Self.draw(panels.footer, at: CGPoint(x: margin, y: margin - 6), in: context)
        }
    }

    /// Render into a newly allocated CGImage (poster / unit tests).
    public func renderImage(
        frame: WorkoutVideoFrameModel,
        staticMap: CGImage,
        panels: WorkoutVideoPanels,
        width: Int,
        height: Int,
        mapSize: CGSize
    ) throws -> CGImage {
        let buffer = try VideoFrameBitmap.makePixelBuffer(width: width, height: height)
        try render(frame: frame, staticMap: staticMap, panels: panels, into: buffer, mapSize: mapSize)
        return try VideoFrameBitmap.makeImage(from: buffer)
    }

    // MARK: - Drawing

    /// Composites `image` unscaled, its bottom-left corner at `origin`.
    private static func draw(_ image: CGImage, at origin: CGPoint, in context: CGContext) {
        context.draw(image, in: CGRect(x: origin.x, y: origin.y, width: CGFloat(image.width), height: CGFloat(image.height)))
    }

    private func drawMarker(at point: CGPoint, in context: CGContext, appearance: PNGSummaryExportAppearance) {
        let radius: CGFloat = 12
        let rect = CGRect(
            x: point.x - radius,
            y: point.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.04, alpha: 1))
        context.fillEllipse(in: rect)
        context.setStrokeColor(CGColor(gray: appearance == .light ? 0 : 1, alpha: 1))
        context.setLineWidth(3)
        context.strokeEllipse(in: rect)
    }

    /// The progress bar along the bottom margin, above the footer row.
    private func drawProgress(
        _ progressValue: Double, in context: CGContext, bounds: CGRect, palette: VideoHUDPalette
    ) {
        let margin = Self.margin
        let barHeight: CGFloat = 10
        let track = CGRect(x: margin, y: margin + 28, width: bounds.width - margin * 2, height: barHeight)
        Self.fillCapsule(track, color: palette.progressTrack, in: context)

        let progress = CGFloat(min(1, max(0, progressValue)))
        if progress > 0 {
            let fill = CGRect(
                x: track.minX, y: track.minY, width: max(barHeight, track.width * progress), height: barHeight
            )
            Self.fillCapsule(fill, color: palette.progressFill, in: context)
        }
    }

    private static func fillCapsule(_ rect: CGRect, color: CGColor, in context: CGContext) {
        let path = CGMutablePath()
        path.addRoundedRect(in: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2)
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath()
    }
}
