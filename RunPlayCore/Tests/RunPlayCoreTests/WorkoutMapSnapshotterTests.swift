import AppKit
import CoreGraphics
import MapKit
import XCTest
@testable import RunPlayCore

final class WorkoutMapSnapshotterTests: XCTestCase {
    func testSnapshotOptionsPreservePlannerMapRectAfterCameraConfiguration() {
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

        XCTAssertEqual(options.size.width, request.size.width, accuracy: 0.001)
        XCTAssertEqual(options.size.height, request.size.height, accuracy: 0.001)
        XCTAssertEqual(options.mapRect.origin.x, mapRect.origin.x, accuracy: 0.001)
        XCTAssertEqual(options.mapRect.origin.y, mapRect.origin.y, accuracy: 0.001)
        XCTAssertEqual(options.mapRect.size.width, mapRect.size.width, accuracy: 0.001)
        XCTAssertEqual(options.mapRect.size.height, mapRect.size.height, accuracy: 0.001)
        XCTAssertEqual(options.camera.pitch, 0, accuracy: 0.001)
        XCTAssertEqual(options.camera.heading, 0, accuracy: 0.001)
    }

    func testSnapshotOptionsUseFlatStandardConfiguration() throws {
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
        let configuration = try XCTUnwrap(
            options.preferredConfiguration as? MKStandardMapConfiguration
        )
        XCTAssertEqual(configuration.elevationStyle, .flat)
        XCTAssertEqual(configuration.emphasisStyle, .default)
    }

    /// MapKit's label anti-aliasing varies by one shade between renders, so
    /// two snapshots of one request are close but not byte-identical. Accept
    /// at most 2 levels per channel and 5% of differing pixels; a larger
    /// difference is a compositing regression. RenderComparison states the
    /// same thresholds for the video-frame comparison.
    func testSnapshotRenderingRepeatsWithinLabelAntiAliasingTolerance() async throws {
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

        RenderComparison.assertMatches(first.cgImage, second.cgImage, "MapKit snapshot")
    }

    func testSessionCancelledBeforeStartThrowsCancellation() async {
        let session = MapKitSnapshotterSession<Int>(options: MKMapSnapshotter.Options()) { _, _ in 1 }
        session.cancel()
        do {
            _ = try await session.start()
            XCTFail("a cancelled session returned a snapshot")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testSessionCancelledWhileRunningThrowsCancellation() async {
        let session = MapKitSnapshotterSession<Int>(options: MKMapSnapshotter.Options()) { _, _ in 1 }
        let running = Task { try await session.start() }
        session.cancel()
        do {
            _ = try await running.value
            XCTFail("a cancelled session returned a snapshot")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testRetinaBackedBasemapNormalizesToRequestedPixelSize() throws {
        let backingImage = try makeImage(width: 400, height: 200)
        let image = NSImage(
            cgImage: backingImage,
            size: NSSize(width: 200, height: 100)
        )

        let normalized = try WorkoutMapSnapshotImageNormalizer.normalizedCGImage(
            from: image,
            targetSize: CGSize(width: 200, height: 100)
        )

        XCTAssertEqual(normalized.width, 200)
        XCTAssertEqual(normalized.height, 100)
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
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw NSError(domain: "test", code: 2)
        }
        return image
    }
}
