import XCTest
@testable import RunPlayStudio
import RunPlayCore
import RunPlayPlatform

@MainActor
final class PNGSummaryExportTests: XCTestCase {
    func testAsyncMapExportWithBlankSnapshotter() async throws {
        let result = try await PNGExportService.exportSummaryPNG(
            workout: sampleWorkout(),
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .dark,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankSnapshotter()
        )
        let size = try XCTUnwrap(PNGExportRenderer.pngPixelSize(of: result.data))
        XCTAssertEqual(size.width, 1_200)
        XCTAssertEqual(size.height, 1_600)
        XCTAssertTrue(result.filename.hasSuffix(".png"))
    }

    func testSolidMapExportSkipsMetricAvailabilityProbe() async throws {
        let recorder = ExportProfileBuilderRecorder()

        _ = try await PNGExportService.exportSummaryPNG(
            workout: sampleWorkout(),
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: BlankSnapshotter(),
            profileBuilder: RecordingExportProfileBuilder(recorder: recorder)
        )

        XCTAssertEqual(recorder.probeCount, 0)
        XCTAssertEqual(recorder.buildModes, [.solid])
    }

    func testMapFailurePropagatesAndMetricsPathRemains() async throws {
        do {
            _ = try await PNGExportService.exportSummaryPNG(
                workout: sampleWorkout(),
                segments: [],
                configuration: PNGSummaryExportConfiguration(
                    includeMap: true,
                    appearance: .light,
                    routeColorMode: .solid
                ),
                mapSnapshotter: AlwaysFailSnapshotter()
            )
            XCTFail("Expected map failure")
        } catch {
            XCTAssertTrue(error is WorkoutMapSnapshotError || "\(error)".contains("Map") || "\(error)".contains("unavailable"))
        }

        let metrics = try await PNGExportService.exportSummaryPNG(
            workout: sampleWorkout(),
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: AlwaysFailSnapshotter()
        )
        XCTAssertFalse(metrics.data.isEmpty)
        let size = try XCTUnwrap(PNGExportRenderer.pngPixelSize(of: metrics.data))
        XCTAssertEqual(size.width, 1_200)
        XCTAssertEqual(size.height, 1_600)
    }

    func testNoGPSFallsBackToMetricsOnlyEvenWhenIncludeMapTrue() async throws {
        let result = try await PNGExportService.exportSummaryPNG(
            workout: RunWorkout(
                metadata: WorkoutMetadata(name: "No GPS", activityType: "run"),
                source: .json,
                routePoints: []
            ),
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: true,
                appearance: .light,
                routeColorMode: .solid
            ),
            mapSnapshotter: AlwaysFailSnapshotter()
        )
        let size = try XCTUnwrap(PNGExportRenderer.pngPixelSize(of: result.data))
        XCTAssertEqual(size.width, 1_200)
        XCTAssertEqual(size.height, 1_600)
    }

    /// PNG export's explicit route-less decision: a run with summary totals and
    /// a standalone heart-rate series but no coordinates degrades to the
    /// metrics-only card rather than drawing an empty map.
    func testHasUsableRouteDetection() {
        XCTAssertTrue(PNGExportService.hasUsableRoute(sampleWorkout()))
        XCTAssertFalse(PNGExportService.hasUsableRoute(RunWorkout(routePoints: [])))

        let routeLess = RunWorkout(
            summary: RunSummary(totalDistanceMeters: 10_000, totalElapsedSeconds: 3_000),
            analysisVersion: RunWorkout.currentAnalysisVersion,
            heartRateSeries: [HeartRateSample(elapsedSeconds: 0, heartRateBPM: 150)]
        )
        XCTAssertFalse(PNGExportService.hasUsableRoute(routeLess))
        XCTAssertTrue(routeLess.hasHeartRateData)
    }

    // MARK: - Helpers

    /// Checks the profile and line builders only; it does not run the export.
    func testCanonicalRouteBuildersProduceLinesAndKeepSegmentsSeparate() throws {
        let workout = sampleWorkout()
        let context = WorkoutAnalysisContext(workout: workout)
        let profile = try RouteMetricProfileBuilder().build(
            routePoints: workout.routePoints,
            context: context,
            mode: .pace
        )
        let lines = try RouteMetricMapLineBuilder().build(
            routePoints: workout.routePoints,
            profile: profile,
            idPrefix: "export-route"
        )
        XCTAssertFalse(lines.lines.isEmpty)
        // Gap preservation: a multi-segment route stays as separate lines.
        let multi = multiSegmentWorkout()
        let multiContext = WorkoutAnalysisContext(workout: multi)
        let solidProfile = try RouteMetricProfileBuilder().build(
            routePoints: multi.routePoints,
            context: multiContext,
            mode: .solid
        )
        let multiLines = try RouteMetricMapLineBuilder().build(
            routePoints: multi.routePoints,
            profile: solidProfile,
            idPrefix: "export-route"
        )
        XCTAssertGreaterThanOrEqual(multiLines.lines.count, 2)
    }

    private func sampleWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        points.reserveCapacity(50)
        for i in 0..<50 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 4),
                    latitude: 37.77 + index * 0.00012,
                    longitude: -122.42 + index * 0.0001,
                    altitudeMeters: 15 + index * 0.15,
                    distanceFromStartMeters: index * 15,
                    elapsedSeconds: index * 4,
                    heartRateBPM: 135 + Double(i % 12)
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "PNG Export Test", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: 735,
                totalElapsedSeconds: 200,
                averagePaceSecondsPerKilometer: 272,
                elevationGainMeters: 7,
                averageHeartRateBPM: 140,
                maxHeartRateBPM: 155
            )
        )
    }

    private func multiSegmentWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<10 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(i) * 3),
                latitude: 37.77 + Double(i) * 0.0001,
                longitude: -122.42,
                distanceFromStartMeters: Double(i) * 10,
                elapsedSeconds: Double(i) * 3,
                routeSegmentIndex: 0
            ))
        }
        for i in 0..<10 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(20 + i) * 3),
                latitude: 37.78 + Double(i) * 0.0001,
                longitude: -122.41,
                distanceFromStartMeters: 100 + Double(i) * 10,
                elapsedSeconds: Double(20 + i) * 3,
                routeSegmentIndex: 1
            ))
        }
        return RunWorkout(routePoints: points)
    }
}

private struct BlankSnapshotter: WorkoutMapSnapshotting {
    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        let width = max(1, Int(request.size.width))
        let height = max(1, Int(request.size.height))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let basemap = context.makeImage()!
        let converter = LinearMapCoordinateConverter(routes: request.routes, size: request.size)
        return try MapSnapshotOverlayComposer.compose(
            basemap: basemap,
            routes: request.routes,
            markers: request.markers,
            converter: converter,
            lineWidth: request.lineWidth
        )
    }
}

private struct AlwaysFailSnapshotter: WorkoutMapSnapshotting {
    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        throw WorkoutMapSnapshotError.snapshotFailed("offline")
    }
}

private final class ExportProfileBuilderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _probeCount = 0
    private var _buildModes: [WorkoutRouteColorMode] = []

    var probeCount: Int {
        lock.withLock { _probeCount }
    }

    var buildModes: [WorkoutRouteColorMode] {
        lock.withLock { _buildModes }
    }

    func recordProbe() {
        lock.withLock { _probeCount += 1 }
    }

    func recordBuild(_ mode: WorkoutRouteColorMode) {
        lock.withLock { _buildModes.append(mode) }
    }
}

private struct RecordingExportProfileBuilder: RouteMetricProfileBuilding {
    let recorder: ExportProfileBuilderRecorder
    private let base = RouteMetricProfileBuilder()

    func build(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        mode: WorkoutRouteColorMode,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfile {
        recorder.recordBuild(mode)
        return try base.build(
            routePoints: routePoints,
            context: context,
            mode: mode,
            policy: policy,
            isCancelled: isCancelled
        )
    }

    func probe(
        routePoints: [RoutePoint],
        context: WorkoutAnalysisContext,
        policy: RouteMetricColorPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteMetricProfileProbe {
        recorder.recordProbe()
        return try base.probe(
            routePoints: routePoints,
            context: context,
            policy: policy,
            isCancelled: isCancelled
        )
    }
}
