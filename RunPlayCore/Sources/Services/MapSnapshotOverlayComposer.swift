import CoreGraphics
import CoreText
import Foundation

/// Composites route lines and endpoint markers onto a basemap image.
///
/// Does not bridge separate `RouteMapLine` values. Does not draw replay/current
/// markers. Unit tests inject a synthetic coordinate converter and blank basemap
/// so they do not depend on Apple map tiles.
public enum MapSnapshotOverlayComposer: Sendable {
    public static let defaultLineWidth: CGFloat = 5
    public static let markerRadius: CGFloat = 10
    public static let markerBorderWidth: CGFloat = 2.5

    /// Draw routes and markers into a new image. The basemap is scaled to `size`, in
    /// pixels; without one the image has the basemap’s own size.
    public static func compose(
        basemap: CGImage,
        size: CGSize? = nil,
        routes: [RouteMapLine],
        markers: [RouteMapMarker],
        converter: any MapCoordinateConverting,
        lineWidth: CGFloat = defaultLineWidth,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> WorkoutMapSnapshotResult {
        if isCancelled() { throw WorkoutMapSnapshotError.cancelled }

        let width = size.map { Int($0.width.rounded()) } ?? basemap.width
        let height = size.map { Int($0.height.rounded()) } ?? basemap.height
        guard width > 0, height > 0 else {
            throw WorkoutMapSnapshotError.compositionFailed(coreLocalized("Basemap has zero size"))
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        // CGContext's bitmap initializer takes a raw data pointer; nil lets CoreGraphics own the buffer.
        guard let context = unsafe CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw WorkoutMapSnapshotError.compositionFailed(coreLocalized("Could not create graphics context"))
        }

        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        context.interpolationQuality = .high

        // MapKit snapshot points and this CGContext both use a bottom-left origin.
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.draw(basemap, in: bounds)

        let containsNoData = try drawRoutes(
            routes, in: context, converter: converter, lineWidth: lineWidth, isCancelled: isCancelled
        )
        try drawMarkers(
            markers, in: context, converter: converter, width: width, height: height, isCancelled: isCancelled
        )

        guard let image = context.makeImage() else {
            throw WorkoutMapSnapshotError.compositionFailed(coreLocalized("Could not finalize composited image"))
        }
        return WorkoutMapSnapshotResult(cgImage: image, containsNoDataLines: containsNoData)
    }

    /// Strokes every route of at least two coordinates in its style. Returns
    /// whether a no-data metric line was drawn.
    private static func drawRoutes(
        _ routes: [RouteMapLine], in context: CGContext, converter: any MapCoordinateConverting,
        lineWidth: CGFloat, isCancelled: @Sendable () -> Bool
    ) throws -> Bool {
        var containsNoData = false

        for route in routes {
            if isCancelled() { throw WorkoutMapSnapshotError.cancelled }
            guard route.coordinates.count >= 2 else { continue }

            if case .metric(_, .noData) = route.style {
                containsNoData = true
            }

            context.saveGState()
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(lineWidth)
            let color = cgColor(for: route.style)
            context.setStrokeColor(color)

            // Convert coordinates directly into the path; avoid allocating an intermediate [CGPoint].
            // Safe: `count >= 2` is enforced above.
            let path = CGMutablePath()
            let coordinates = route.coordinates
            path.move(to: converter.point(for: coordinates[0]))
            for index in 1..<coordinates.count {
                path.addLine(to: converter.point(for: coordinates[index]))
            }
            context.addPath(path)
            context.strokePath()
            context.restoreGState()
        }
        return containsNoData
    }

    /// Draws each start and finish marker that falls at least partly inside
    /// the image, with its glyph.
    private static func drawMarkers(
        _ markers: [RouteMapMarker], in context: CGContext, converter: any MapCoordinateConverting,
        width: Int, height: Int, isCancelled: @Sendable () -> Bool
    ) throws {
        for marker in markers {
            if isCancelled() { throw WorkoutMapSnapshotError.cancelled }
            // Export never includes live replay markers.
            guard marker.style == .start || marker.style == .finish else { continue }

            let point = converter.point(for: marker.coordinate)
            // Skip markers that fall completely outside the image.
            if point.x < -markerRadius || point.y < -markerRadius
                || point.x > CGFloat(width) + markerRadius
                || point.y > CGFloat(height) + markerRadius {
                continue
            }

            let fill = markerFillColor(marker.style)
            let border = CGColor(gray: 1, alpha: 1)

            context.saveGState()
            let diameter = markerRadius * 2
            let rect = CGRect(
                x: point.x - markerRadius,
                y: point.y - markerRadius,
                width: diameter,
                height: diameter
            )
            context.setFillColor(fill)
            context.fillEllipse(in: rect)
            context.setStrokeColor(border)
            context.setLineWidth(markerBorderWidth)
            context.strokeEllipse(in: rect)

            // Core Text uses the same bottom-left coordinate system here.
            // The bold system font; Core Text returns nil only if it has no UI font.
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 11, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 11, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: marker.style.glyph, attributes: attrs)
            )
            let bounds = CTLineGetBoundsWithOptions(line, [])
            context.textPosition = CGPoint(
                x: point.x - bounds.midX,
                y: point.y - bounds.midY
            )
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    // MARK: - Colors

    private static func cgColor(for style: RouteMapLineStyle) -> CGColor {
        switch style {
        case .primary:
            return RouteMetricPalette.cgColor(hex: 0x0A84FF, alpha: 1)
        case .comparison:
            return RouteMetricPalette.cgColor(hex: 0xFF9F0A, alpha: 1)
        case .metric(let mode, let bucket):
            return RouteMetricPalette.cgColor(mode: mode, bucket: bucket)
        case .highlight:
            // Live-map emphasis only; the PNG snapshot never composes a
            // highlight line, so fall back to the primary color.
            return RouteMetricPalette.cgColor(hex: 0x0A84FF, alpha: 1)
        }
    }

    private static func markerFillColor(_ style: RouteMapMarkerStyle) -> CGColor {
        switch style {
        case .start:
            return RouteMetricPalette.cgColor(hex: 0x30D158, alpha: 1)
        case .finish:
            return RouteMetricPalette.cgColor(hex: 0xFF453A, alpha: 1)
        case .current, .primaryCurrent, .comparisonCurrent:
            return RouteMetricPalette.cgColor(hex: 0xFFD60A, alpha: 1)
        }
    }
}

/// Linear projector for tests: maps lat/lon into a fixed image via simple scaling.
public struct LinearMapCoordinateConverter: MapCoordinateConverting, Sendable {
    public let minLatitude: Double
    public let maxLatitude: Double
    public let minLongitude: Double
    public let maxLongitude: Double
    public let size: CGSize

    public init(
        minLatitude: Double,
        maxLatitude: Double,
        minLongitude: Double,
        maxLongitude: Double,
        size: CGSize
    ) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
        self.size = size
    }

    public init(routes: [RouteMapLine], size: CGSize) {
        var minLat = Double.infinity
        var maxLat = -Double.infinity
        var minLon = Double.infinity
        var maxLon = -Double.infinity
        var hasCoords = false

        // Single pass over all coordinates — avoids flatMap/map intermediate arrays for min/max.
        for route in routes {
            for coordinate in route.coordinates {
                hasCoords = true
                if coordinate.latitude < minLat { minLat = coordinate.latitude }
                if coordinate.latitude > maxLat { maxLat = coordinate.latitude }
                if coordinate.longitude < minLon { minLon = coordinate.longitude }
                if coordinate.longitude > maxLon { maxLon = coordinate.longitude }
            }
        }

        self.minLatitude = hasCoords ? minLat : 0
        self.maxLatitude = hasCoords ? maxLat : 1
        self.minLongitude = hasCoords ? minLon : 0
        self.maxLongitude = hasCoords ? maxLon : 1
        self.size = size
    }

    public func point(for coordinate: RouteMapCoordinate) -> CGPoint {
        let latSpan = max(maxLatitude - minLatitude, 0.000_001)
        let lonSpan = max(maxLongitude - minLongitude, 0.000_001)
        let x = CGFloat((coordinate.longitude - minLongitude) / lonSpan) * size.width
        // Match AppKit snapshot points: north (higher latitude) is larger y.
        let y = CGFloat((coordinate.latitude - minLatitude) / latSpan) * size.height
        return CGPoint(x: x, y: y)
    }
}
