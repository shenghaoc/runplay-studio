import RunPlayTestSupport
import CoreGraphics
import Foundation
import MapKit
import Testing
@testable import RunPlayCore

@Suite struct WorkoutMapSnapshotterTests {
    @Test func testSnapshotOptionsPreservePlannerMapRectAfterCameraConfiguration() {
        let request = WorkoutMapSnapshotRequest(
            size: CGSize(width: 1_120, height: 560),
            appearance: .light,
            routes: [],
            markers: []
        )
        let center = MKMapPoint(
            CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        )
        let mapRect = MKMapRect(
            x: center.x - 1_000_000,
            y: center.y - 500_000,
            width: 2_000_000,
            height: 1_000_000
        )

        let options = MapKitWorkoutMapSnapshotter.makeSnapshotOptions(
            request: request,
            mapRect: mapRect
        )

        #expect(abs(options.size.width - request.size.width) <= 0.001)
        #expect(abs(options.size.height - request.size.height) <= 0.001)
        #expect(abs(options.mapRect.origin.x - mapRect.origin.x) <= 0.001)
        #expect(abs(options.mapRect.origin.y - mapRect.origin.y) <= 0.001)
        #expect(abs(options.mapRect.size.width - mapRect.size.width) <= 0.001)
        #expect(abs(options.mapRect.size.height - mapRect.size.height) <= 0.001)
        #expect(abs(options.camera.pitch - 0) <= 0.001)
        #expect(abs(options.camera.heading - 0) <= 0.001)
    }

    @Test func testSnapshotOptionsUseFlatStandardConfiguration() throws {
        let request = WorkoutMapSnapshotRequest(
            size: CGSize(width: 1_120, height: 560),
            appearance: .light,
            routes: [],
            markers: []
        )
        let center = MKMapPoint(
            CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
        )
        let mapRect = MKMapRect(
            x: center.x - 1_000_000,
            y: center.y - 500_000,
            width: 2_000_000,
            height: 1_000_000
        )
        let options = MapKitWorkoutMapSnapshotter.makeSnapshotOptions(
            request: request,
            mapRect: mapRect
        )
        let configuration = try #require(
            options.preferredConfiguration as? MKStandardMapConfiguration
        )
        #expect(configuration.elevationStyle == .flat)
        #expect(configuration.emphasisStyle == .default)
    }

    /// MapKit's label anti-aliasing varies by one shade between renders, so
    /// two snapshots of one request are close but not byte-identical. Accept
    /// at most 2 levels per channel and 5% of differing pixels; a larger
    /// difference is a compositing regression. `ImageSnapshotStrategy.mapSnapshot`
    /// states the shared tolerance for map snapshots and video frames.
    @Test func testSnapshotRenderingRepeatsWithinLabelAntiAliasingTolerance() async throws {
        let coordinates: [RouteMapCoordinate] = stride(from: 0, through: 60, by: 3).compactMap { offset in
            RouteMapCoordinate(
                latitude: 37.76 + Double(offset) * 0.0004,
                longitude: -122.45 + Double(offset) * 0.0005
            )
        }
        let request = WorkoutMapSnapshotRequest(
            size: CGSize(width: 600, height: 300),
            appearance: .light,
            routes: [RouteMapLine(id: "tolerance", coordinates: coordinates, style: .primary)],
            markers: []
        )
        let snapshotter = MapKitWorkoutMapSnapshotter()
        let first = try await snapshotter.makeSnapshot(request: request)
        let second = try await snapshotter.makeSnapshot(request: request)

        if let (message, _) = ImageSnapshotStrategy.mapSnapshot.diffing.diffV2(
            first.cgImage.snapshotImage,
            second.cgImage.snapshotImage
        ) {
            Issue.record("MapKit snapshot: \(message)")
        }
    }

    @Test func testSessionCancelledBeforeStartThrowsCancellation() async {
        let session = MapKitSnapshotterSession<Int>(options: MKMapSnapshotter.Options()) { _, _ in 1 }
        session.cancel()
        await #expect(throws: CancellationError.self) {
            try await session.start()
        }
    }

    @Test func testSessionCancelledWhileRunningThrowsCancellation() async {
        let session = MapKitSnapshotterSession<Int>(options: MKMapSnapshotter.Options()) { _, _ in 1 }
        let running = Task { try await session.start() }
        session.cancel()
        await #expect(throws: CancellationError.self) {
            try await running.value
        }
    }

    @Test func testRetinaBackedBasemapNormalizesToRequestedPixelSize() throws {
        let backingImage = try makeImage(width: 400, height: 200)

        let normalized = try WorkoutMapSnapshotImageNormalizer.normalizedCGImage(
            from: backingImage,
            targetSize: CGSize(width: 200, height: 100)
        )

        #expect(normalized.width == 200)
        #expect(normalized.height == 100)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "test", code: 1)
        }
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "test", code: 2)
        }
        return image
    }
}
