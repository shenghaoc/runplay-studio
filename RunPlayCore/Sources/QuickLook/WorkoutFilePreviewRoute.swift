import CoreGraphics
import Foundation
import ImageIO
import MapKit
import UniformTypeIdentifiers

/// A route as lines on a flat map, for a picture without map tiles.
///
/// The points are `MKMapPoint` values, the Web Mercator plane of the app's
/// map, so the drawn shape has the proportions of the route on that map.
/// Making them is arithmetic: no map is loaded and nothing uses the network.
public struct WorkoutFilePreviewRoute: Sendable, Equatable {
    /// One line per route segment, so no line crosses a recording gap.
    public let lines: [[CGPoint]]
    /// The rectangle that holds the lines with a margin, y pointing south.
    public let bounds: CGRect

    /// The most points that a picture draws; a longer route is thinned.
    static let maxDrawnPointCount = 4_000

    /// `nil` when `points` holds no usable coordinate.
    public init?(points: [RoutePoint]) {
        let routes = RouteMapContent.segmentedRoutes(idPrefix: "preview", points: points, style: .primary)
        guard let rect = RouteMapContent.fittedMapRect(routes: routes) else { return nil }
        let total = routes.reduce(0) { $0 + $1.coordinates.count }
        let step = max(1, Int((Double(total) / Double(Self.maxDrawnPointCount)).rounded(.up)))
        lines = routes.map { route in
            Self.thinned(route.coordinates, step: step).map { coordinate in
                let point = MKMapPoint(coordinate.mapKitCoordinate)
                return CGPoint(x: point.x, y: point.y)
            }
        }
        bounds = CGRect(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
    }

    /// Every `step`th coordinate, and always the last one.
    private static func thinned(_ coordinates: [RouteMapCoordinate], step: Int) -> [RouteMapCoordinate] {
        guard step > 1, coordinates.count > 2 else { return coordinates }
        var kept = stride(from: 0, to: coordinates.count, by: step).map { coordinates[$0] }
        if (coordinates.count - 1) % step != 0, let last = coordinates.last {
            kept.append(last)
        }
        return kept
    }

    /// Where a map point is in a picture of `size`, with the route fitted
    /// inside `size` at its own proportions and y pointing up.
    func position(of point: CGPoint, in size: CGSize) -> CGPoint {
        let scale = min(size.width / bounds.width, size.height / bounds.height)
        let left = (size.width - bounds.width * scale) / 2
        let bottom = (size.height - bounds.height * scale) / 2
        return CGPoint(
            x: left + (point.x - bounds.minX) * scale,
            y: bottom + (bounds.maxY - point.y) * scale
        )
    }

    /// Draws the lines, a filled dot at the start and a ring at the finish.
    public func draw(in context: CGContext, size: CGSize) {
        let lineWidth = max(2, min(size.width, size.height) / 110)
        context.saveGState()
        context.setLineWidth(lineWidth)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setStrokeColor(Self.lineColor)
        for line in lines where !line.isEmpty {
            let positions = line.map { position(of: $0, in: size) }
            context.addLines(between: positions.count == 1 ? [positions[0], positions[0]] : positions)
            context.strokePath()
        }
        let ends = lines.flatMap { $0 }
        if let start = ends.first, let finish = ends.last {
            let radius = lineWidth * 1.6
            let finishCentre = position(of: finish, in: size)
            let ring = CGRect(x: finishCentre.x - radius, y: finishCentre.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(Self.finishFillColor)
            context.fillEllipse(in: ring)
            context.strokeEllipse(in: ring)
            let startCentre = position(of: start, in: size)
            context.setFillColor(Self.lineColor)
            context.fillEllipse(in: CGRect(
                x: startCentre.x - radius, y: startCentre.y - radius, width: radius * 2, height: radius * 2
            ))
        }
        context.restoreGState()
    }

    /// The line colour: readable on a light and on a dark background.
    static let lineColor = CGColor(srgbRed: 1, green: 0.42, blue: 0.04, alpha: 1)
    static let finishFillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// The picture as a PNG with a transparent background.
    public func pngData(pixelSize: CGSize = CGSize(width: 1_600, height: 1_000)) -> Data? {
        guard
            let context = unsafe CGContext(
                data: nil,
                width: Int(pixelSize.width),
                height: Int(pixelSize.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        draw(in: context, size: pixelSize)
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
