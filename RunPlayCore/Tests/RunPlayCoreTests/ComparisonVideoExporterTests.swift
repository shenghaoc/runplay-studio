import CoreGraphics
import Foundation
import Testing
import os
@testable import RunPlayCore

@Suite struct ComparisonVideoExporterTests {
    @Test func testDistanceExportProducesValidMP4() async throws {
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

        #expect(result.frameCount == 150)
        #expect(result.width == 320)
        #expect(result.height == 180)
        #expect(result.framesPerSecond == 10)
        #expect(result.alignmentMode == .distance)
        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(result.fileSizeBytes > 0)
        #expect(abs(result.outputDurationSeconds - 15) <= 0.05)
    }

    @Test func testCancellationDuringExport() async throws {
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

            let error = #expect(throws: (any Error).self, Comment(rawValue: row.name)) {
                try outcome.get()
            }
            if let error {
                #expect((error as? ComparisonVideoExportError) == .cancelled, "\(row.name): \(error)")
            }
            #expect(try Data(contentsOf: destination) == original, Comment(rawValue: row.name))
        }
    }

    @Test func testFrameRendererDimensions() throws {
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
        #expect(image.width == 320)
        #expect(image.height == 180)
    }

    @Test func testComparisonHUDUsesTheFramesLocaleForModeAndQuality() throws {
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
        #expect(english.alignmentCaption == "Route-Aware Alignment")
        #expect(renderer.panelRows(for: english).deltas.first { $0.label == "Quality" }?.value == "Excellent")

        let simplified = frame(locale: "zh-Hans_CN")
        #expect(simplified.alignmentCaption == "对齐方式：路线感知")
        #expect(renderer.panelRows(for: simplified).deltas.first { $0.label == "质量" }?.value == "优秀")
        let policy = WorkoutVideoExportPolicy.poster
        let map = try makeSolidMap(width: policy.width, height: policy.height)
        let image = try renderer.renderImage(
            frame: simplified, staticMap: map, width: policy.width, height: policy.height,
            mapSize: CGSize(width: policy.width, height: policy.height)
        )
        #expect(image.width == policy.width)
    }

    /// Frames at the video and poster sizes carry the Apple Maps credit in both
    /// appearances and alignment modes, with the tallest Deltas panel (every
    /// Route-Aware row plus the far-apart note), the stacked P and C panels,
    /// the progress bar, and its caption kept clear.
    @Test func testFrameRendererDrawsMapAttributionClearOfTheHUD() throws {
        // The frame size and the alignment mode set the panel heights
        // together, so every pair of the two is a row. The appearance only
        // picks the badge and the colours: each one appears with each size
        // and each mode.
        let rows: [(policy: WorkoutVideoExportPolicy, appearance: PNGSummaryExportAppearance,
                    mode: ComparisonAlignmentMode)] = [
            (.production, .light, .distance),
            (.production, .dark, .routeAware),
            (.poster, .dark, .distance),
            (.poster, .light, .routeAware)
        ]
        let renderer = ComparisonVideoFrameRenderer()
        for row in rows {
            let policy = row.policy
            let size = CGSize(width: policy.width, height: policy.height)
            let map = try makeSolidMap(width: policy.width, height: policy.height)
            let model = ComparisonVideoFrameModel(
                sample: makeFrameSample(alignmentMode: row.mode, progress: 0.5),
                primaryTitle: "Primary Run",
                comparisonTitle: "Comparison Run",
                primaryMarkerPixel: CGPoint(x: size.width / 2, y: size.height / 2),
                comparisonMarkerPixel: CGPoint(x: size.width / 2 + 40, y: size.height / 2),
                appearance: row.appearance,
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
                try VideoMapAttribution.badge(for: row.appearance),
                isDrawnClearIn: image,
                "\(policy.width)×\(policy.height) \(row.appearance) \(row.mode)"
            )
        }
    }

    @Test func testPosterCarriesTheMapAttribution() async throws {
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
            #expect(poster.image.width == WorkoutVideoExportPolicy.poster.width)
            #expect(poster.image.height == WorkoutVideoExportPolicy.poster.height)
            // The poster shows the middle of the replay.
            #expect(poster.alignmentMode == .distance)
            #expect(poster.sample.progress > 0)
            #expect(poster.sample.progress < 1)
            try VideoFramePixels.assertCredit(
                try VideoMapAttribution.badge(for: appearance),
                isDrawnClearIn: poster.image,
                "\(appearance) poster"
            )
        }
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
            try Test.cancel("Could not create solid map image")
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
