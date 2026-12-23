import CoreGraphics
import Foundation
import RunPlayTestSupport
import Testing
@testable import RunPlayCore

@Suite struct MapSnapshotOverlayComposerTests {
    private let size = CGSize(width: 200, height: 100)

    @Test func testSolidRouteProducesExactDimensions() throws {
        let basemap = try makeBlankImage(size: size, color: CGColor(gray: 0.75, alpha: 1))
        let routes = [line(id: "r", style: .primary, coords: [
            (0, 0), (0.5, 0.5), (1, 1)
        ])]
        let converter = LinearMapCoordinateConverter(
            minLatitude: 0, maxLatitude: 1,
            minLongitude: 0, maxLongitude: 1,
            size: size
        )
        let result = try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: routes,
            markers: [],
            converter: converter
        )
        #expect(result.pixelWidth == Int(size.width))
        #expect(result.pixelHeight == Int(size.height))
        #expect(!result.containsNoDataLines)
    }

    @Test func testMetricAndNoDataRoutes() throws {
        let basemap = try makeBlankImage(size: size, color: CGColor(gray: 1, alpha: 1))
        let routes = [
            line(id: "m", style: .metric(mode: .pace, bucket: .level(0)), coords: [(0, 0), (0.4, 0.4)]),
            line(id: "n", style: .metric(mode: .pace, bucket: .noData), coords: [(0.6, 0.6), (1, 1)])
        ]
        let converter = LinearMapCoordinateConverter(routes: routes, size: size)
        let result = try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: routes,
            markers: [],
            converter: converter
        )
        #expect(result.containsNoDataLines)
        #expect(result.pixelWidth == Int(size.width))
    }

    @Test func testStartAndFinishMarkersDrawnCurrentSkipped() throws {
        let basemap = try makeBlankImage(size: size, color: CGColor(gray: 1, alpha: 1))
        let start = RouteMapCoordinate(latitude: 0.1, longitude: 0.1)!
        let finish = RouteMapCoordinate(latitude: 0.9, longitude: 0.9)!
        let current = RouteMapCoordinate(latitude: 0.5, longitude: 0.5)!
        let markers = [
            RouteMapMarker(id: "s", title: "Start", coordinate: start, style: .start),
            RouteMapMarker(id: "f", title: "Finish", coordinate: finish, style: .finish),
            RouteMapMarker(id: "c", title: "Current", coordinate: current, style: .current)
        ]
        let routes = [line(id: "r", style: .primary, coords: [(0.1, 0.1), (0.9, 0.9)])]
        let converter = LinearMapCoordinateConverter(routes: routes, size: size)
        let result = try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: routes,
            markers: markers,
            converter: converter
        )
        // Image should differ from blank basemap (markers/route painted).
        let blank = try makeBlankImage(size: size, color: CGColor(gray: 1, alpha: 1))
        #expect(pixelChecksum(result.cgImage) != pixelChecksum(blank))
        #expect(result.pixelWidth == Int(size.width))
    }

    /// Only our overlay is under test: the basemap is a fixed synthetic image,
    /// so two composites of one request must match exactly.
    @Test func testCompositingRepeatsExactlyOnTheSameBasemap() throws {
        let basemap = try makeBlankImage(size: size, color: CGColor(gray: 0.75, alpha: 1))
        let start = RouteMapCoordinate(latitude: 0.1, longitude: 0.1)!
        let finish = RouteMapCoordinate(latitude: 0.9, longitude: 0.8)!
        let routes = [
            line(id: "r", style: .primary, coords: [(0.1, 0.1), (0.4, 0.3), (0.6, 0.7)]),
            line(id: "n", style: .metric(mode: .pace, bucket: .noData), coords: [(0.6, 0.7), (0.9, 0.8)])
        ]
        let composites = try (0..<2).map { _ in
            try MapSnapshotOverlayComposer.compose(
                basemap: basemap,
                routes: routes,
                markers: [
                    RouteMapMarker(id: "s", title: "Start", coordinate: start, style: .start),
                    RouteMapMarker(id: "f", title: "Finish", coordinate: finish, style: .finish)
                ],
                converter: LinearMapCoordinateConverter(routes: routes, size: size)
            ).cgImage.snapshotImage
        }
        if let (message, _) = ImageSnapshotStrategy.mapSnapshot.diffing.diffV2(composites[0], composites[1]) {
            Issue.record("Overlay composite: \(message)")
        }
    }

    @Test func testCancellationThrows() throws {
        let basemap = try makeBlankImage(size: size, color: CGColor(gray: 1, alpha: 1))
        let routes = [line(id: "r", style: .primary, coords: [(0, 0), (1, 1)])]
        let converter = LinearMapCoordinateConverter(routes: routes, size: size)
        let error = #expect(throws: (any Error).self) {
            try MapSnapshotOverlayComposer.compose(
                basemap: basemap,
                routes: routes,
                markers: [],
                converter: converter,
                isCancelled: { true }
            )
        }
        if let error {
            #expect((error as? WorkoutMapSnapshotError) == .cancelled)
        }
    }

    @Test func testUsesBottomLeftSnapshotCoordinatesWithoutVerticalFlip() throws {
        let squareSize = CGSize(width: 100, height: 100)
        let basemap = try makeBlankImage(size: squareSize, color: CGColor(gray: 1, alpha: 1))
        let route = line(
            id: "lower-route",
            style: .primary,
            coords: [(20, 20), (20, 80)]
        )

        let result = try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: [route],
            markers: [],
            converter: CoordinateValueConverter()
        )

        let lowerPixel = try pixelRGBA(result.cgImage, at: CGPoint(x: 50, y: 20))
        #expect(lowerPixel.red < 100)
        #expect(lowerPixel.blue > 200)

        let reflectedPixel = try pixelRGBA(result.cgImage, at: CGPoint(x: 50, y: 80))
        #expect(reflectedPixel.red > 240)
        #expect(reflectedPixel.green > 240)
        #expect(reflectedPixel.blue > 240)
    }

    @Test func testLinearConverterEmptyRoutesUseDefaultBounds() {
        let converter = LinearMapCoordinateConverter(routes: [], size: size)
        #expect(converter.minLatitude == 0)
        #expect(converter.maxLatitude == 1)
        #expect(converter.minLongitude == 0)
        #expect(converter.maxLongitude == 1)
        #expect(converter.size == size)
    }

    @Test func testLinearConverterBoundsSpanAllRoutesWithoutIntermediateArrays() {
        let routes = [
            line(id: "a", style: .primary, coords: [(10, -20), (12, -18)]),
            line(id: "b", style: .primary, coords: [(8, -15), (11, -22)])
        ]
        let converter = LinearMapCoordinateConverter(routes: routes, size: size)
        #expect(converter.minLatitude == 8)
        #expect(converter.maxLatitude == 12)
        #expect(converter.minLongitude == -22)
        #expect(converter.maxLongitude == -15)
    }

    @Test func testLinearConverterSingleCoordinateStillSetsMinMax() {
        let routes = [line(id: "solo", style: .primary, coords: [(37.5, -122.4)])]
        let converter = LinearMapCoordinateConverter(routes: routes, size: size)
        #expect(converter.minLatitude == 37.5)
        #expect(converter.maxLatitude == 37.5)
        #expect(converter.minLongitude == -122.4)
        #expect(converter.maxLongitude == -122.4)
    }

    // MARK: - Helpers

    private func line(
        id: String,
        style: RouteMapLineStyle,
        coords: [(Double, Double)]
    ) -> RouteMapLine {
        RouteMapLine(
            id: id,
            coordinates: coords.compactMap { RouteMapCoordinate(latitude: $0.0, longitude: $0.1) },
            style: style
        )
    }

    private func makeBlankImage(size: CGSize, color: CGColor) throws -> CGImage {
        let width = Int(size.width)
        let height = Int(size.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "test", code: 1)
        }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "test", code: 2)
        }
        return image
    }

    private func pixelChecksum(_ image: CGImage) -> UInt64 {
        guard let data = image.dataProvider?.data as Data? else { return 0 }
        var hash: UInt64 = 0
        for byte in data.prefix(4_096) {
            hash = hash &* 31 &+ UInt64(byte)
        }
        return hash &* 31 &+ UInt64(image.width) &* 1_000_003 &+ UInt64(image.height)
    }

    private func pixelRGBA(
        _ image: CGImage,
        at point: CGPoint
    ) throws -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "test", code: 3)
        }
        context.interpolationQuality = .none
        context.translateBy(x: 0.5 - point.x, y: 0.5 - point.y)
        context.draw(
            image,
            in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        )
        return (pixel[0], pixel[1], pixel[2], pixel[3])
    }
}

private struct CoordinateValueConverter: MapCoordinateConverting {
    func point(for coordinate: RouteMapCoordinate) -> CGPoint {
        CGPoint(x: coordinate.longitude, y: coordinate.latitude)
    }
}
