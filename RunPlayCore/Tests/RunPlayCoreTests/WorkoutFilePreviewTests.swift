import CoreGraphics
import Foundation
import ImageIO
import MapKit
import Testing
@testable import RunPlayCore

/// The Quick Look preview of a workout file: what it shows for a run, what it
/// says for a file that is not one, the shape of the route and the HTML page.
/// Files are the committed fixtures, or temporary files that each test removes.
@Suite struct WorkoutFilePreviewTests {
    private static let english = Locale(identifier: "en_US")

    // MARK: - A run

    @Test func testGPXRunShowsNameDateNumbersAndRoute() throws {
        let url = try Self.fixtureURL("realistic_5k_run.gpx")
        let workout = try WorkoutImporterFactory.importWorkout(from: url)

        let preview = WorkoutFilePreview.make(fileAt: url, locale: Self.english)

        #expect(preview.title == workout.displayName)
        #expect(preview.subtitle?.isEmpty == false)
        #expect(preview.message == nil)
        #expect(preview.facts.map(\.label) == ["Distance", "Time", "Average pace"])
        #expect(preview.facts.map(\.value) == [
            DisplayFormatter.formatDistance(workout.summary.totalDistanceMeters, locale: Self.english),
            DisplayFormatter.formatDuration(workout.summary.totalElapsedSeconds),
            DisplayFormatter.formatPace(workout.summary.averagePaceSecondsPerKilometer, locale: Self.english),
        ])
        let route = try #require(preview.route)
        #expect(route.lines.reduce(0) { $0 + $1.count } == workout.routePoints.count)
    }

    @Test func testTCXAndFITRunsHavePreviews() throws {
        let tcx = WorkoutFilePreview.make(fileAt: try Self.fixtureURL("sample-run.tcx"), locale: Self.english)
        #expect(tcx.message == nil)
        #expect(tcx.facts.count == 3)
        #expect(tcx.route != nil)

        let fitURL = try Self.temporaryFile(named: "run.fit", data: FITImporterFixtureBuilder.sampleRun())
        defer { try? FileManager.default.removeItem(at: fitURL.deletingLastPathComponent()) }
        let fit = WorkoutFilePreview.make(fileAt: fitURL, locale: Self.english)
        #expect(fit.message == nil)
        #expect(fit.facts.count == 3)
        #expect(fit.route != nil)
    }

    @Test func testLabelsFollowTheLocale() throws {
        let url = try Self.fixtureURL("realistic_5k_run.gpx")
        let simplified = WorkoutFilePreview.make(fileAt: url, locale: Locale(identifier: "zh-Hans"))
        let traditional = WorkoutFilePreview.make(fileAt: url, locale: Locale(identifier: "zh-Hant"))
        #expect(simplified.facts.map(\.label) == ["距离", "时间", "平均配速"])
        #expect(traditional.facts.map(\.label) == ["距離", "時間", "平均配速"])
    }

    @Test func testRunWithoutARouteShowsTheNumbersOnly() throws {
        var workout = try WorkoutImporterFactory.importWorkout(from: try Self.fixtureURL("realistic_5k_run.gpx"))
        workout.routePoints = []

        let preview = WorkoutFilePreview(workout: workout, locale: Self.english)
        let page = WorkoutFilePreviewPage(preview, locale: Self.english)

        #expect(preview.route == nil)
        #expect(preview.facts.count == 3)
        #expect(page.routePNG == nil)
        #expect(!page.html.contains("<img"))
        #expect(page.html.contains("<dt>Distance</dt>"))
    }

    // MARK: - Not a run

    @Test func testDamagedFileGivesTheImportersMessage() throws {
        let url = try Self.temporaryFile(named: "broken.gpx", data: Data("<gpx><trk><trkseg><trkpt lat=".utf8))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let expected = #expect(throws: (any Error).self) { try WorkoutImporterFactory.importWorkout(from: url) }

        let preview = WorkoutFilePreview.make(fileAt: url, locale: Self.english)

        #expect(preview.title == "broken.gpx")
        #expect(preview.facts.isEmpty)
        #expect(preview.route == nil)
        #expect(preview.message == (expected as? any LocalizedError)?.errorDescription)
        #expect(preview.message?.isEmpty == false)
    }

    @Test func testNonRunningActivityGivesAMessage() throws {
        let url = try Self.temporaryFile(named: "ride.fit", data: FITImporterFixtureBuilder.sampleRide())
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let preview = WorkoutFilePreview.make(fileAt: url, locale: Self.english)

        #expect(preview.facts.isEmpty)
        #expect(preview.message?.contains("non-running activity") == true)
    }

    /// The preview reads through the importers, so their byte limit holds: a
    /// file one byte over it is refused, not parsed.
    @Test func testFileOverTheImportersByteLimitIsRefused() throws {
        let url = try Self.temporaryFile(named: "huge.gpx", data: Data())
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(WorkoutImportResourceLimits.maxSourceFileBytes) + 1)
        try handle.close()

        let preview = WorkoutFilePreview.make(fileAt: url, locale: Self.english)

        #expect(preview.facts.isEmpty)
        #expect(preview.message == WorkoutResourceLimitError
            .sourceFileTooLarge(limitBytes: WorkoutImportResourceLimits.maxSourceFileBytes).errorDescription)
    }

    @Test func testErrorWithoutATextGivesTheGeneralMessage() {
        struct Opaque: Error {}
        let preview = WorkoutFilePreview.make(
            fileAt: URL(filePath: "/nowhere/run.fit"),
            locale: Self.english,
            importer: { _ in throw Opaque() }
        )
        #expect(preview.title == "run.fit")
        #expect(preview.message == "RunPlay Studio cannot read this file as a run.")
    }

    // MARK: - Time limit

    /// The importer is still blocked when the preview arrives, so the answer
    /// can only be the time limit's.
    @Test func testSlowImportGivesAMessageAtTheTimeLimit() async throws {
        let importMayEnd = DispatchSemaphore(value: 0)
        defer { importMayEnd.signal() }

        let preview = await WorkoutFilePreview.load(
            fileAt: URL(filePath: "/nowhere/slow.gpx"),
            timeLimit: .milliseconds(50),
            locale: Self.english,
            importer: { _ in
                importMayEnd.wait()
                throw WorkoutImportError.parsingError("late")
            }
        )

        #expect(preview.title == "slow.gpx")
        #expect(preview.message == "This file takes too long to read, so it has no preview.")
    }

    @Test func testLoadReturnsTheRunWhenTheImportIsInTime() async throws {
        let url = try Self.fixtureURL("realistic_5k_run.gpx")
        let preview = await WorkoutFilePreview.load(fileAt: url, locale: Self.english)
        #expect(preview == WorkoutFilePreview.make(fileAt: url, locale: Self.english))
    }

    // MARK: - Route shape

    /// One hundredth of a degree is twice as tall as it is wide on the map at
    /// 60° north, and the preview keeps the proportions of `MKMapPoint`.
    @Test func testRouteKeepsTheMapsProportions() throws {
        let corners = [(60.0, 10.0), (60.0, 10.01), (60.01, 10.01), (60.01, 10.0)]
        let route = try #require(WorkoutFilePreviewRoute(points: Self.points(corners)))
        let line = try #require(route.lines.first)
        let width = line[1].x - line[0].x
        let height = line[1].y - line[2].y

        #expect(abs(height / width - 2) < 0.01)
        let west = MKMapPoint(CLLocationCoordinate2D(latitude: 60, longitude: 10))
        #expect(line[0] == CGPoint(x: west.x, y: west.y))
        #expect(route.bounds.contains(line[0]) && route.bounds.contains(line[2]))

        // North is up and east is right in the picture.
        let size = CGSize(width: 400, height: 400)
        #expect(route.position(of: line[2], in: size).y > route.position(of: line[1], in: size).y)
        #expect(route.position(of: line[1], in: size).x > route.position(of: line[0], in: size).x)
        let drawnWidth = route.position(of: line[1], in: size).x - route.position(of: line[0], in: size).x
        let drawnHeight = route.position(of: line[2], in: size).y - route.position(of: line[1], in: size).y
        #expect(abs(drawnHeight / drawnWidth - 2) < 0.01)
    }

    @Test func testRecordingGapSplitsTheLine() throws {
        var points = Self.points([(1.30, 103.80), (1.31, 103.81), (1.35, 103.85), (1.36, 103.86)])
        points[2].routeSegmentIndex = 1
        points[3].routeSegmentIndex = 1
        let route = try #require(WorkoutFilePreviewRoute(points: points))
        #expect(route.lines.map(\.count) == [2, 2])
    }

    @Test func testLongRouteIsThinnedAndKeepsItsEnds() throws {
        let coordinates = (0..<20_000).map { (1.30 + Double($0) * 0.000_01, 103.80) }
        let route = try #require(WorkoutFilePreviewRoute(points: Self.points(coordinates)))
        let line = try #require(route.lines.first)
        let first = MKMapPoint(CLLocationCoordinate2D(latitude: 1.30, longitude: 103.80))
        let last = MKMapPoint(CLLocationCoordinate2D(latitude: coordinates[19_999].0, longitude: 103.80))

        #expect(line.count <= WorkoutFilePreviewRoute.maxDrawnPointCount)
        #expect(line.count >= WorkoutFilePreviewRoute.maxDrawnPointCount / 2)
        #expect(line.first == CGPoint(x: first.x, y: first.y))
        #expect(line.last == CGPoint(x: last.x, y: last.y))
    }

    /// Short segments count against the same limit. Some are left out, and
    /// each one that is drawn is still a line, not a dot, and not joined.
    @Test func testManyShortSegmentsStayWithinTheLimit() throws {
        var points = Self.points((0..<5_000).map { (1.30 + Double($0) * 0.000_01, 103.80) })
        for index in points.indices { points[index].routeSegmentIndex = index / 2 }
        let route = try #require(WorkoutFilePreviewRoute(points: points))

        #expect(route.lines.count == WorkoutFilePreviewRoute.maxDrawnPointCount / 2)
        try #require(route.lines.allSatisfy { $0.count == 2 })
        #expect(route.lines.first?.first == Self.mapPoint(points[0]))
        #expect(route.lines.last?.last == Self.mapPoint(points[4_999]))
        // Both points of a line are neighbours in the file, and the lines left
        // out are spread over the route: never two in a row.
        let step = route.lines[0][0].y - route.lines[0][1].y
        for line in route.lines { #expect(abs(line[0].y - line[1].y - step) < step * 0.01) }
        for (line, next) in zip(route.lines, route.lines.dropFirst()) {
            #expect(line[1].y - next[0].y < step * 3.5)
        }
    }

    /// Long segments among very many short ones: none of the long ones is left
    /// out, and all that are drawn keep their ends.
    @Test func testLongAndShortSegmentsShareTheLimit() throws {
        // 3,000 segments; every thousandth has 3,000 points, the others 2.
        var points: [RoutePoint] = []
        var ends: [[CGPoint]] = []
        for segment in 0..<3_000 {
            let count = segment % 1_000 == 500 ? 3_000 : 2
            var added = Self.points((0..<count).map { (1.30 + Double(points.count + $0) * 0.000_01, 103.80) })
            for index in added.indices { added[index].routeSegmentIndex = segment }
            ends.append([Self.mapPoint(added[0]), Self.mapPoint(added[count - 1])])
            points += added
        }
        let route = try #require(WorkoutFilePreviewRoute(points: points))

        let drawn = route.lines.reduce(0) { $0 + $1.count }
        #expect(drawn <= WorkoutFilePreviewRoute.maxDrawnPointCount)
        #expect(drawn >= WorkoutFilePreviewRoute.maxDrawnPointCount * 9 / 10)
        let drawnEnds = route.lines.map { [$0[0], $0[$0.count - 1]] }
        #expect(Set(drawnEnds).isSubset(of: Set(ends)))
        for long in [500, 1_500, 2_500] { #expect(drawnEnds.contains(ends[long])) }
        #expect(drawnEnds.first == ends.first)
        #expect(drawnEnds.last == ends.last)
    }

    /// When every segment fits with its two ends, all are drawn, and the rest
    /// of the limit goes to the points between.
    @Test func testAllSegmentsAreDrawnWhenTheirEndsFit() throws {
        var points = Self.points((0..<10_000).map { (1.30 + Double($0) * 0.000_01, 103.80) })
        for index in points.indices { points[index].routeSegmentIndex = index / 10 }
        let route = try #require(WorkoutFilePreviewRoute(points: points))

        #expect(route.lines.count == 1_000)
        #expect(route.lines.allSatisfy { $0.count >= 2 })
        #expect(route.lines.reduce(0) { $0 + $1.count } == WorkoutFilePreviewRoute.maxDrawnPointCount)
    }

    @Test func testARouteWithinTheLimitIsNotThinned() throws {
        var points = Self.points((0..<4_000).map { (1.30 + Double($0) * 0.000_01, 103.80) })
        for index in points.indices { points[index].routeSegmentIndex = index / 3 }
        let route = try #require(WorkoutFilePreviewRoute(points: points))
        #expect(route.lines.flatMap { $0 } == points.map(Self.mapPoint))
        #expect(route.lines.count == 1_334)
    }

    @Test func testNoUsableCoordinateGivesNoRoute() {
        #expect(WorkoutFilePreviewRoute(points: []) == nil)
        #expect(WorkoutFilePreviewRoute(points: Self.points([(.nan, 10)])) == nil)
    }

    @Test func testRoutePictureIsATransparentPNGWithTheLine() throws {
        let route = try #require(WorkoutFilePreviewRoute(points: Self.points([(1.30, 103.80), (1.31, 103.82)])))
        let data = try #require(route.pngData(pixelSize: CGSize(width: 200, height: 100)))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 200 && image.height == 100)

        let pixels = try Self.rgbaPixels(of: image)
        let opaque = stride(from: 3, to: pixels.count, by: 4).count { pixels[$0] == 255 }
        #expect(pixels[3] == 0, "the corner is transparent")
        #expect(opaque > 100, "the line is drawn")
        #expect(opaque < 200 * 100 / 2, "the background is not filled")
    }

    // MARK: - Page

    @Test func testPageHoldsTheTextAndRefersToTheRoutePicture() throws {
        let preview = WorkoutFilePreview.make(fileAt: try Self.fixtureURL("realistic_5k_run.gpx"), locale: Self.english)
        let page = WorkoutFilePreviewPage(preview, locale: Self.english)

        #expect(page.routePNG != nil)
        #expect(page.html.contains("<html lang=\"en-Latn-US\">"))
        #expect(page.html.contains("<h1>\(preview.title)</h1>"))
        #expect(page.html.contains("<dt>Average pace</dt><dd>\(preview.facts[2].value)</dd>"))
        #expect(page.html.contains("<img src=\"cid:route.png\" alt=\"Route of this run\">"))
        #expect(page.html.contains("color-scheme: light dark"))
    }

    /// A name from a file is text, never markup, and the page can load only
    /// its own route picture.
    @Test func testPageEscapesFileTextAndLoadsNothingElse() {
        let preview = WorkoutFilePreview(
            fileName: "<script>alert(1)</script>&\"'.gpx",
            message: "<img src=x onerror=alert(1)>"
        )
        let page = WorkoutFilePreviewPage(preview, locale: Self.english)

        #expect(!page.html.contains("<script"))
        #expect(!page.html.contains("<img"))
        #expect(page.html.contains("&lt;script&gt;alert(1)&lt;/script&gt;&amp;&quot;&#39;.gpx"))
        #expect(page.html.contains("&lt;img src=x onerror=alert(1)&gt;"))
        #expect(page.html.contains("default-src 'none'; img-src cid:; style-src 'unsafe-inline'"))
        #expect(!page.html.contains("://"))
    }

    /// A combining mark after a delimiter makes one `Character` of the two.
    @Test func testADelimiterWithACombiningMarkIsEscaped() {
        for (delimiter, escaped) in [("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;"), ("'", "&#39;")] {
            #expect(WorkoutFilePreviewPage.escaped("a\(delimiter)\u{0301}b") == "a\(escaped)\u{0301}b")
        }
    }

    // MARK: - Helpers

    private static func points(_ coordinates: [(Double, Double)]) -> [RoutePoint] {
        coordinates.enumerated().map { index, coordinate in
            RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                latitude: coordinate.0,
                longitude: coordinate.1
            )
        }
    }

    private static func mapPoint(_ point: RoutePoint) -> CGPoint {
        let point = MKMapPoint(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
        return CGPoint(x: point.x, y: point.y)
    }

    private static func fixtureURL(_ name: String) throws -> URL {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayCore
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio/Resources/fixtures")
            .appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw WorkoutImportError.fileNotFound(url)
        }
        return url
    }

    /// A file in its own new temporary folder; the caller removes the folder.
    private static func temporaryFile(named name: String, data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkoutFilePreviewTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private static func rgbaPixels(of image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        return pixels
    }
}
