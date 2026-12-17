import CoreGraphics
import os
import XCTest
@testable import RunPlayPlatform
import RunPlayCore

final class ComparisonVideoExporterTests: XCTestCase {
    func testDistanceExportProducesValidMP4() async throws {
        let primary = makeWorkout(distanceMeters: 800, pace: 300)
        let comparison = makeWorkout(distanceMeters: 800, pace: 330, latOffset: 0.0001)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)

        let exporter = ComparisonVideoExporter(
            mapPreparer: SyntheticComparisonVideoMapPreparer()
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("comparison-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try await exporter.export(
            pair: pair,
            configuration: ComparisonVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                alignmentMode: .distance
            ),
            destinationURL: destination,
            policy: .unitTest,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )

        XCTAssertEqual(result.frameCount, 150)
        XCTAssertEqual(result.width, 320)
        XCTAssertEqual(result.height, 180)
        XCTAssertEqual(result.framesPerSecond, 10)
        XCTAssertEqual(result.alignmentMode, .distance)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertGreaterThan(result.fileSizeBytes, 0)
        XCTAssertEqual(result.outputDurationSeconds, 15, accuracy: 0.05)
    }

    func testPosterRendersMidpoint() async throws {
        let primary = makeWorkout(distanceMeters: 600, pace: 300)
        let comparison = makeWorkout(distanceMeters: 600, pace: 300, latOffset: 0.0001)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let exporter = ComparisonVideoExporter(
            mapPreparer: SyntheticComparisonVideoMapPreparer()
        )
        let map = try await exporter.prepareMap(
            pair: pair,
            configuration: ComparisonVideoExportConfiguration(),
            policy: .unitTest
        )
        let poster = try exporter.renderPosterResult(
            pair: pair,
            configuration: ComparisonVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .dark,
                alignmentMode: .distance
            ),
            mapPreparation: map,
            primaryContext: WorkoutAnalysisContext(workout: primary),
            comparisonContext: WorkoutAnalysisContext(workout: comparison),
            snapshot: nil,
            policy: .unitTest
        )
        XCTAssertEqual(poster.image.width, 320)
        XCTAssertEqual(poster.image.height, 180)
        XCTAssertEqual(poster.alignmentMode, .distance)
        XCTAssertGreaterThan(poster.sample.progress, 0)
        XCTAssertLessThan(poster.sample.progress, 1)
    }

    func testCancellationDuringExport() async throws {
        let primary = makeWorkout(distanceMeters: 1_200, pace: 300)
        let comparison = makeWorkout(distanceMeters: 1_200, pace: 300, latOffset: 0.0001)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        // Each row cancels the export at one fixed point, and each point has
        // its own handler: the map overlay stops with a snapshot error, the
        // encoder with a video error.
        let rows: [(name: String, mapPreparer: any ComparisonVideoMapPreparing, cancelsWhileEncoding: Bool)] = [
            ("map overlay", CancellingComparisonVideoMapPreparer(), false),
            ("first encoded frames", SyntheticComparisonVideoMapPreparer(), true)
        ]
        for row in rows {
            let exporter = ComparisonVideoExporter(mapPreparer: row.mapPreparer)
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("comparison-cancel-\(UUID().uuidString).mp4")
            let original = Data("preserve me".utf8)
            try original.write(to: destination)
            defer { try? FileManager.default.removeItem(at: destination) }

            // The export runs in its own task, so cancelling it leaves the
            // test's task alone. The progress callback cancels that task
            // through the box, whichever task the exporter calls it on.
            let exportTask = ExportTaskBox()
            let task = Task {
                try await exporter.export(
                    pair: pair,
                    configuration: ComparisonVideoExportConfiguration(
                        duration: .fifteenSeconds,
                        appearance: .light,
                        alignmentMode: .distance
                    ),
                    destinationURL: destination,
                    policy: .unitTest,
                    primaryContext: WorkoutAnalysisContext(workout: primary),
                    comparisonContext: WorkoutAnalysisContext(workout: comparison)
                ) { progress in
                    if row.cancelsWhileEncoding, progress.phase == .encoding, progress.completedFrames > 0 {
                        exportTask.cancel()
                    }
                }
            }
            exportTask.hold(task)
            let outcome = await task.result

            XCTAssertThrowsError(try outcome.get(), row.name) { error in
                XCTAssertEqual(error as? ComparisonVideoExportError, .cancelled, "\(row.name): \(error)")
            }
            XCTAssertEqual(try Data(contentsOf: destination), original, row.name)
        }
    }

    func testFrameRendererDimensions() throws {
        let sample = ComparisonVideoFrameSample(
            frameIndex: 0,
            frameCount: 10,
            progress: 0,
            alignmentMode: .distance,
            domainPositionMeters: 0,
            domainLengthMeters: 1_000,
            alignmentBlockIndex: nil,
            alignmentBlockCount: nil,
            primaryDistanceMeters: 0,
            comparisonDistanceMeters: 0,
            primaryElapsedSeconds: 0,
            comparisonElapsedSeconds: 0,
            elapsedDeltaSeconds: 0,
            primaryActiveSeconds: 0,
            comparisonActiveSeconds: 0,
            activeDeltaSeconds: 0,
            primaryActivePaceSecondsPerKm: 300,
            comparisonActivePaceSecondsPerKm: 310,
            activePaceDeltaSecondsPerKm: -10,
            spatialSeparationMeters: nil,
            primaryRoutePosition: nil,
            comparisonRoutePosition: nil,
            alignmentQuality: nil,
            alignmentStatusLabel: nil
        )
        let model = ComparisonVideoFrameModel(
            sample: sample,
            primaryTitle: "Primary Run With A Very Long Name That Should Truncate Safely",
            comparisonTitle: "Comparison Run Also Long",
            primaryMarkerPixel: CGPoint(x: 40, y: 40),
            comparisonMarkerPixel: CGPoint(x: 80, y: 60),
            appearance: .light
        )
        let map = try makeSolidMap(width: 320, height: 180)
        let renderer = ComparisonVideoFrameRenderer()
        let image = try renderer.renderImage(
            frame: model,
            staticMap: map,
            width: 320,
            height: 180,
            mapSize: CGSize(width: 320, height: 180)
        )
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 180)
    }

    func testComparisonHUDUsesTheFramesLocaleForModeAndQuality() throws {
        let renderer = ComparisonVideoFrameRenderer()
        func frame(locale: String) -> ComparisonVideoFrameModel {
            ComparisonVideoFrameModel(
                sample: makeFrameSample(alignmentMode: .routeAware, progress: 0.5),
                primaryTitle: "Primary Run",
                comparisonTitle: "Comparison Run",
                primaryMarkerPixel: nil,
                comparisonMarkerPixel: nil,
                appearance: .light,
                locale: Locale(identifier: locale)
            )
        }

        // The export overrides the test process language; the frame is the
        // input to the real caption and panel drawing code.
        let english = frame(locale: "en_US")
        XCTAssertEqual(english.alignmentCaption, "Route-Aware Alignment")
        XCTAssertEqual(renderer.panelRows(for: english).deltas.first { $0.label == "Quality" }?.value, "Excellent")

        let simplified = frame(locale: "zh-Hans_CN")
        XCTAssertEqual(simplified.alignmentCaption, "对齐方式：路线感知")
        XCTAssertEqual(renderer.panelRows(for: simplified).deltas.first { $0.label == "质量" }?.value, "优秀")
        let policy = WorkoutVideoExportPolicy.poster
        let map = try makeSolidMap(width: policy.width, height: policy.height)
        let image = try renderer.renderImage(
            frame: simplified, staticMap: map, width: policy.width, height: policy.height,
            mapSize: CGSize(width: policy.width, height: policy.height)
        )
        XCTAssertEqual(image.width, policy.width)
    }

    /// Frames at the video and poster sizes carry the Apple Maps credit in both
    /// appearances and alignment modes, with the tallest Deltas panel (every
    /// Route-Aware row plus the far-apart note), the stacked P and C panels,
    /// the progress bar, and its caption kept clear.
    func testFrameRendererDrawsMapAttributionClearOfTheHUD() throws {
        let renderer = ComparisonVideoFrameRenderer()
        for policy in [WorkoutVideoExportPolicy.production, .poster] {
            let size = CGSize(width: policy.width, height: policy.height)
            let map = try makeSolidMap(width: policy.width, height: policy.height)
            for appearance in PNGSummaryExportAppearance.allCases {
                let badge = try VideoMapAttribution.badge(for: appearance)
                for mode in [ComparisonAlignmentMode.distance, .routeAware] {
                    let model = ComparisonVideoFrameModel(
                        sample: makeFrameSample(alignmentMode: mode, progress: 0.5),
                        primaryTitle: "Primary Run",
                        comparisonTitle: "Comparison Run",
                        primaryMarkerPixel: CGPoint(x: size.width / 2, y: size.height / 2),
                        comparisonMarkerPixel: CGPoint(x: size.width / 2 + 40, y: size.height / 2),
                        appearance: appearance,
                        routesAreWidelySeparated: true
                    )
                    let image = try renderer.renderImage(
                        frame: model,
                        staticMap: map,
                        width: policy.width,
                        height: policy.height,
                        mapSize: size
                    )
                    try VideoFramePixels.assertCredit(
                        badge,
                        isDrawnClearIn: image,
                        "\(policy.width)×\(policy.height) \(appearance) \(mode)"
                    )
                }
            }
        }
    }

    func testPosterCarriesTheMapAttribution() async throws {
        let primary = makeWorkout(distanceMeters: 600, pace: 300)
        let comparison = makeWorkout(distanceMeters: 600, pace: 300, latOffset: 0.0001)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let exporter = ComparisonVideoExporter(
            mapPreparer: SyntheticComparisonVideoMapPreparer()
        )
        // The sheet prepares the map at the video size and renders the poster
        // from it at half size.
        let map = try await exporter.prepareMap(
            pair: pair,
            configuration: ComparisonVideoExportConfiguration(),
            policy: .production
        )
        for appearance in PNGSummaryExportAppearance.allCases {
            let poster = try exporter.renderPosterResult(
                pair: pair,
                configuration: ComparisonVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: appearance,
                    alignmentMode: .distance
                ),
                mapPreparation: map,
                primaryContext: WorkoutAnalysisContext(workout: primary),
                comparisonContext: WorkoutAnalysisContext(workout: comparison),
                snapshot: nil,
                policy: .poster
            )
            XCTAssertEqual(poster.image.width, WorkoutVideoExportPolicy.poster.width)
            try VideoFramePixels.assertCredit(
                try VideoMapAttribution.badge(for: appearance),
                isDrawnClearIn: poster.image,
                "\(appearance) poster"
            )
        }
    }

    /// Delta text states one identity only. `formatSignedDurationDelta` appends
    /// "slower"/"faster" unless suppressed, which previously produced the
    /// self-contradictory "C faster by 0:19 /km slower" in exported frames.
    func testDeltaLabelsCarryASingleIdentity() {
        let renderer = ComparisonVideoFrameRenderer()

        let slowerPrimary = renderer.formatDelta(19, kind: .pace)
        XCTAssertEqual(slowerPrimary, "C faster by 0:19 /km")

        let fasterPrimary = renderer.formatDelta(-19, kind: .pace)
        XCTAssertEqual(fasterPrimary, "P faster by 0:19 /km")

        for text in [slowerPrimary, fasterPrimary] {
            XCTAssertFalse(text.contains("slower"), "leaked formatter label in \(text)")
            XCTAssertFalse(text.hasSuffix(" "), "trailing separator in \(text)")
            XCTAssertEqual(
                text.components(separatedBy: "faster").count - 1,
                1,
                "delta text must state faster/slower exactly once: \(text)"
            )
        }

        // delta = primary - comparison; positive means primary took more time.
        XCTAssertEqual(renderer.formatDelta(42, kind: .time), "C ahead by 0:42")
        XCTAssertEqual(renderer.formatDelta(-42, kind: .time), "P ahead by 0:42")
        XCTAssertEqual(renderer.formatDelta(0, kind: .time), "Tie")
        XCTAssertEqual(renderer.formatDelta(nil, kind: .pace), "Unavailable")
    }

    // MARK: - Fixtures

    /// A mid-replay sample with every optional Route-Aware field set, so a
    /// Route-Aware frame draws the tallest Deltas panel.
    private func makeFrameSample(
        alignmentMode: ComparisonAlignmentMode,
        progress: Double
    ) -> ComparisonVideoFrameSample {
        ComparisonVideoFrameSample(
            frameIndex: Int(progress * 9),
            frameCount: 10,
            progress: progress,
            alignmentMode: alignmentMode,
            domainPositionMeters: progress * 1_000,
            domainLengthMeters: 1_000,
            alignmentBlockIndex: 1,
            alignmentBlockCount: 3,
            primaryDistanceMeters: progress * 1_000,
            comparisonDistanceMeters: progress * 1_010,
            primaryElapsedSeconds: progress * 300,
            comparisonElapsedSeconds: progress * 310,
            elapsedDeltaSeconds: progress * -10,
            primaryActiveSeconds: progress * 290,
            comparisonActiveSeconds: progress * 305,
            activeDeltaSeconds: progress * -15,
            primaryActivePaceSecondsPerKm: 300,
            comparisonActivePaceSecondsPerKm: 310,
            activePaceDeltaSecondsPerKm: -10,
            spatialSeparationMeters: 4,
            primaryRoutePosition: nil,
            comparisonRoutePosition: nil,
            alignmentQuality: .excellent,
            alignmentStatusLabel: nil
        )
    }

    private func makeWorkout(
        distanceMeters: Double,
        pace: Double,
        latOffset: Double = 0
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var d = 0.0
        let speed = 1000.0 / pace
        while d <= distanceMeters {
            let elapsed = d / speed
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 37.7749 + latOffset + d / 111_000,
                longitude: -122.4194,
                distanceFromStartMeters: d,
                elapsedSeconds: elapsed,
                paceSecondsPerKilometer: pace,
                routeSegmentIndex: 0
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + 25)
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Test Run"),
            routePoints: points
        )
    }

    private func makeSolidMap(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ), let image = context.makeImage() else {
            throw XCTSkip("Could not create solid map image")
        }
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

/// Holds the task of one export, so that code on any task can cancel it.
/// A cancel that arrives before the task is held applies when it is held.
private final class ExportTaskBox: Sendable {
    private struct State {
        var task: Task<ComparisonVideoExportResult, any Error>?
        var isCancelRequested = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func hold(_ task: Task<ComparisonVideoExportResult, any Error>) {
        let isCancelRequested = state.withLock { state in
            state.task = task
            return state.isCancelRequested
        }
        if isCancelRequested {
            task.cancel()
        }
    }

    func cancel() {
        let task = state.withLock { state in
            state.isCancelRequested = true
            return state.task
        }
        task?.cancel()
    }
}

/// A stand-in for the map preparer that cancels the running export at the
/// overlay step. It is not the production map preparer: it takes the
/// synthetic basemap, cancels, then draws an empty overlay with
/// `MapSnapshotOverlayComposer`, which reports the cancel.
private struct CancellingComparisonVideoMapPreparer: ComparisonVideoMapPreparing {
    func prepare(
        request: ComparisonVideoMapPreparationRequest
    ) async throws -> ComparisonVideoMapPreparation {
        let map = try await SyntheticComparisonVideoMapPreparer().prepare(request: request)
        withUnsafeCurrentTask { $0?.cancel() }
        _ = try MapSnapshotOverlayComposer.compose(
            basemap: map.staticMapImage,
            routes: [],
            markers: [],
            converter: LinearMapCoordinateConverter(routes: [], size: request.size),
            isCancelled: { Task.isCancelled }
        )
        return map
    }
}
