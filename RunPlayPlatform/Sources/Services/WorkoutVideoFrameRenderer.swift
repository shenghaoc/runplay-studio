import AppKit
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import RunPlayCore

/// Core Graphics renderer for one offline video frame into a BGRA pixel buffer.
///
/// Not main-actor isolated. Does not call MapKit, SwiftUI, or live view state.
public struct WorkoutVideoFrameRenderer: Sendable {
    public init() {}

    /// Draw `frame` into a locked BGRA `pixelBuffer` using `staticMap` as background.
    public func render(
        frame: WorkoutVideoFrameModel,
        staticMap: CGImage,
        into pixelBuffer: CVPixelBuffer,
        mapSize: CGSize
    ) throws {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw WorkoutVideoExportError.frameRenderingFailed("Pixel buffer has zero size")
        }
        let attribution = try VideoMapAttribution.badge(for: frame.appearance, locale: frame.locale)

        try VideoFrameBitmap.draw(into: pixelBuffer) { context, bounds in
            let palette = Palette(appearance: frame.appearance)

            // Opaque fill first so incomplete draws never leave transparent frames.
            context.setFillColor(palette.background.cgColor)
            context.fill(bounds)

            // Static map — cover the full frame (aspect-fill top-down canvas).
            VideoHUDDrawing.drawMap(staticMap, in: context, bounds: bounds)

            // Moving marker in map pixel space scaled to frame.
            if let marker = frame.markerPixel {
                let scaleX = CGFloat(width) / max(mapSize.width, 1)
                let scaleY = CGFloat(height) / max(mapSize.height, 1)
                let scaled = CGPoint(x: marker.x * scaleX, y: marker.y * scaleY)
                drawMarker(at: scaled, in: context, palette: palette)
            }

            drawHeader(frame: frame, in: context, bounds: bounds, palette: palette)
            drawMetricsPanel(frame: frame, in: context, bounds: bounds, palette: palette)
            let attributionFrame = VideoMapAttribution.frame(for: attribution, in: bounds)
            VideoHUDDrawing.drawProgress(
                frame.progress,
                caption: frame.progressCaption,
                locale: frame.locale,
                in: context,
                bounds: bounds,
                palette: palette.hud,
                captionMaxWidth: VideoMapAttribution.captionMaxWidth(
                    besideBadgeFrame: attributionFrame,
                    in: bounds
                )
            )
            // Last, so nothing covers the Apple Maps credit.
            context.draw(attribution, in: attributionFrame)
        }
    }

    /// Render into a newly allocated CGImage (poster / unit tests).
    public func renderImage(
        frame: WorkoutVideoFrameModel,
        staticMap: CGImage,
        width: Int,
        height: Int,
        mapSize: CGSize
    ) throws -> CGImage {
        let buffer = try VideoFrameBitmap.makePixelBuffer(width: width, height: height)
        try render(frame: frame, staticMap: staticMap, into: buffer, mapSize: mapSize)
        return try VideoFrameBitmap.makeImage(from: buffer)
    }

    // MARK: - Drawing

    private func drawMarker(at point: CGPoint, in context: CGContext, palette: Palette) {
        let radius: CGFloat = 12
        let rect = CGRect(
            x: point.x - radius,
            y: point.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.saveGState()
        context.setFillColor(palette.markerFill.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor(palette.markerBorder.cgColor)
        context.setLineWidth(3)
        context.strokeEllipse(in: rect)
        context.restoreGState()
    }

    private func drawHeader(
        frame: WorkoutVideoFrameModel,
        in context: CGContext,
        bounds: CGRect,
        palette: Palette
    ) {
        let margin: CGFloat = 28
        let panelWidth = min(bounds.width * 0.55, 720)
        let panelHeight: CGFloat = 78
        // Top of frame in bottom-left coordinates.
        let panelY = bounds.height - margin - panelHeight
        let panelRect = CGRect(x: margin, y: panelY, width: panelWidth, height: panelHeight)
        VideoHUDDrawing.fillRoundedPanel(panelRect, in: context, color: palette.panelBackground, radius: 12)

        let titleFont = NSFont.systemFont(ofSize: 22, weight: .semibold)
        let dateFont = NSFont.systemFont(ofSize: 15, weight: .regular)
        let language = VideoHUDText.languageTag(for: frame.locale)
        VideoHUDText.draw(
            frame.workoutTitle,
            font: titleFont,
            color: palette.primaryText,
            language: language,
            at: CGPoint(x: panelRect.minX + 16, y: panelRect.maxY - 36),
            maxWidth: panelRect.width - 32,
            in: context
        )
        VideoHUDText.draw(
            frame.workoutDateText,
            font: dateFont,
            color: palette.secondaryText,
            language: language,
            at: CGPoint(x: panelRect.minX + 16, y: panelRect.minY + 16),
            maxWidth: panelRect.width - 32,
            in: context
        )
    }

    /// The metrics panel's label/value rows in the frame's language.
    static func metricRows(for frame: WorkoutVideoFrameModel) -> [(label: String, value: String)] {
        let locale = frame.locale
        var rows: [(label: String, value: String)] = [
            (platformLocalized("Elapsed", locale: locale), frame.formattedElapsed),
            (platformLocalized("Active", locale: locale), frame.formattedActive),
            (platformLocalized("Distance", locale: locale), frame.formattedDistance),
            (platformLocalized("Active Pace", locale: locale), frame.formattedPace),
            (platformLocalized("Heart Rate", locale: locale), frame.formattedHeartRate),
            (platformLocalized("Elevation", locale: locale), frame.formattedElevation),
        ]
        if let state = frame.stateLabel {
            rows.append((platformLocalized("State", locale: locale), state))
        }
        rows.append((platformLocalized("Route Color", locale: locale), frame.routeColorMode.localizedName(locale: locale)))
        return rows
    }

    /// Column layout of the metrics panel: values start after the widest
    /// label (never left of the original 140 pt) and the panel widens for a
    /// long value, within the frame.
    static func metricColumns(
        for rows: [(label: String, value: String)],
        language: String,
        frameWidth: CGFloat
    ) -> VideoHUDText.RowColumns {
        VideoHUDText.rowColumns(
            labels: rows.map(\.label),
            values: rows.map(\.value),
            labelFont: metricLabelFont,
            valueFont: metricValueFont,
            language: language,
            inset: 14,
            gap: 16,
            minimumValueOffset: 140,
            minimumPanelWidth: 320,
            maximumPanelWidth: max(320, frameWidth * 0.45)
        )
    }

    private static var metricLabelFont: NSFont { .systemFont(ofSize: 13, weight: .medium) }
    private static var metricValueFont: NSFont { .monospacedDigitSystemFont(ofSize: 14, weight: .semibold) }

    private func drawMetricsPanel(
        frame: WorkoutVideoFrameModel,
        in context: CGContext,
        bounds: CGRect,
        palette: Palette
    ) {
        let margin: CGFloat = 28
        let language = VideoHUDText.languageTag(for: frame.locale)
        let rows = Self.metricRows(for: frame)
        let columns = Self.metricColumns(for: rows, language: language, frameWidth: bounds.width)

        let rowHeight: CGFloat = 26
        let panelHeight = CGFloat(rows.count) * rowHeight + 28
        let panelRect = CGRect(
            x: margin,
            y: margin + 52,
            width: columns.panelWidth,
            height: panelHeight
        )
        VideoHUDDrawing.fillRoundedPanel(panelRect, in: context, color: palette.panelBackground, radius: 12)

        var y = panelRect.maxY - 22
        for (label, value) in rows {
            VideoHUDText.draw(
                label,
                font: Self.metricLabelFont,
                color: palette.secondaryText,
                language: language,
                at: CGPoint(x: panelRect.minX + columns.inset, y: y - 4),
                maxWidth: columns.valueOffset - columns.inset - 8,
                in: context
            )
            VideoHUDText.draw(
                value,
                font: Self.metricValueFont,
                color: palette.primaryText,
                language: language,
                at: CGPoint(x: panelRect.minX + columns.valueOffset, y: y - 4),
                maxWidth: columns.valueWidth,
                in: context
            )
            y -= rowHeight
        }
    }

    // MARK: - Palette

    @dynamicMemberLookup
    private struct Palette {
        let hud: VideoHUDPalette
        let markerFill: NSColor
        let markerBorder: NSColor

        init(appearance: PNGSummaryExportAppearance) {
            hud = VideoHUDPalette(appearance: appearance)
            markerFill = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.04, alpha: 1)
            switch appearance {
            case .light:
                markerBorder = NSColor.black
            case .dark:
                markerBorder = NSColor.white
            }
        }

        subscript<Value>(dynamicMember keyPath: KeyPath<VideoHUDPalette, Value>) -> Value {
            hud[keyPath: keyPath]
        }
    }
}
