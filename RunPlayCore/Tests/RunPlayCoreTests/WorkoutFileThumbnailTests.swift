import CoreGraphics
import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutFileThumbnailTests {
    private static let fileURL = URL(fileURLWithPath: "/nonexistent/run.gpx")

    private static func workout(pointCount: Int) -> RunWorkout {
        var points: [RoutePoint] = []
        for index in 0..<pointCount {
            let step = Double(index)
            points.append(RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_783_234_800 + step * 10),
                latitude: 1.30 + step * 0.001,
                longitude: 103.80 + step * 0.001,
                distanceFromStartMeters: step * 150,
                elapsedSeconds: step * 10
            ))
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Run", startDate: Date(timeIntervalSince1970: 1_783_234_800)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(totalDistanceMeters: 1_500, totalElapsedSeconds: 100)
        )
    }

    private func bitmap(side: Int) throws -> CGContext {
        // The initializer takes a raw data pointer; nil lets Core Graphics own the buffer.
        try #require(unsafe CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }

    /// Red, green, blue and alpha of one pixel, counted from the top left.
    private func pixel(_ context: CGContext, x: Int, y: Int) throws -> [UInt8] {
        let data = try #require(context.data)
        let offset = y * context.bytesPerRow + x * 4
        // The context owns the buffer and outlives the read, and the offset is inside it.
        return (0..<4).map { unsafe data.load(fromByteOffset: offset + $0, as: UInt8.self) }
    }

    @Test func testAFileWithARouteHasAThumbnailOfThatRoute() async throws {
        let run = Self.workout(pointCount: 11)

        let thumbnail = try #require(await WorkoutFileThumbnail.load(fileAt: Self.fileURL) { _ in run })

        // The same route picture as the Quick Look preview of the file.
        #expect(thumbnail.route == WorkoutFilePreviewRoute(points: run.routePoints))
    }

    /// Without a route there is nothing to draw, and Finder keeps its icon.
    @Test func testAFileWithoutARouteHasNoThumbnail() async {
        let run = Self.workout(pointCount: 0)

        #expect(await WorkoutFileThumbnail.load(fileAt: Self.fileURL) { _ in run } == nil)
    }

    @Test func testAFileThatCannotBeReadHasNoThumbnail() async {
        let thumbnail = await WorkoutFileThumbnail.load(fileAt: Self.fileURL) { _ in
            throw WorkoutImportError.unsupportedFormat("xyz")
        }

        #expect(thumbnail == nil)
    }

    @Test func testAFileThatTakesTooLongHasNoThumbnail() async {
        let run = Self.workout(pointCount: 11)
        let release = DispatchSemaphore(value: 0)

        // The import ends only after the load has given up. The limit is for a
        // load that never does.
        let thumbnail = await WorkoutFileThumbnail.load(fileAt: Self.fileURL, timeLimit: .milliseconds(20)) { _ in
            _ = release.wait(timeout: .now() + 60)
            return run
        }
        release.signal()

        #expect(thumbnail == nil)
    }

    /// The card is a light square in the middle, the corners of the picture
    /// stay clear, and the route's line is on the card.
    @Test func testTheDrawingIsALightCardWithTheRouteLine() throws {
        let thumbnail = WorkoutFileThumbnail(route: try #require(WorkoutFilePreviewRoute(points: Self.workout(pointCount: 11).routePoints)))
        let context = try bitmap(side: 256)

        thumbnail.draw(in: context, size: CGSize(width: 256, height: 256))

        #expect(try pixel(context, x: 1, y: 1)[3] == 0, "outside the card nothing is drawn")
        #expect(try pixel(context, x: 254, y: 254)[3] == 0)
        // A point of the card away from the route: light and opaque.
        let card = try pixel(context, x: 60, y: 60)
        #expect(card[3] == 255)
        #expect(card[0] > 240 && card[1] > 240 && card[2] > 230)
        // The route goes from the south-west to the north-east: orange
        // pixels are on that diagonal, and the centre is one of them.
        let centre = try pixel(context, x: 128, y: 128)
        #expect(centre[0] > 230 && centre[1] > 80 && centre[1] < 140 && centre[2] < 60)
    }

    /// The line is twice as thick as in a preview at every icon size, also
    /// where the preview's own line is thicker than its minimum.
    @Test(arguments: [128, 1_024])
    func testTheLineIsTwiceAsThickAsInAPreview(side: Int) throws {
        func orangeRows(lineScale: CGFloat) throws -> Int {
            let route = try #require(WorkoutFilePreviewRoute(points: Self.workout(pointCount: 11).routePoints))
            let context = try bitmap(side: side)
            route.draw(in: context, size: CGSize(width: side, height: side), lineScale: lineScale)
            // A quarter along the route, away from the dots at its ends.
            return try (0..<side).count { try pixel(context, x: side * 2 / 5, y: $0)[3] > 127 }
        }

        let preview = try orangeRows(lineScale: 1)
        let thumbnail = try orangeRows(lineScale: WorkoutFileThumbnail.lineScale)

        #expect(preview > 0)
        #expect(abs(thumbnail - 2 * preview) <= 2, "\(preview) and \(thumbnail) rows")
    }

    @Test func testTheCardIsCentredInAWidePicture() {
        let card = WorkoutFileThumbnail.cardRect(in: CGSize(width: 400, height: 200))

        #expect(card == CGRect(x: 110, y: 10, width: 180, height: 180))
    }
}
