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

    @Test func testSessionCancelledBeforeStartThrowsCancellation() async {
        let session = MapKitSnapshotterSession<Int>(
            snapshotter: OfflineSnapshotter(onStart: { Issue.record("a cancelled session must not start") })
        ) { _, _ in 1 }
        session.cancel()
        await #expect(throws: CancellationError.self) {
            try await session.start()
        }
    }

    /// The fake answers inside `cancel()`, as MapKit may, so this also fails
    /// by hanging if the session cancels while it holds its lock.
    @Test(.timeLimit(.minutes(1)))
    func testSessionCancelledWhileRunningThrowsCancellation() async {
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let session = MapKitSnapshotterSession<Int>(
            snapshotter: OfflineSnapshotter(onStart: { startedContinuation.yield() })
        ) { _, _ in 1 }
        let running = Task { try await session.start() }
        for await _ in started { break }
        session.cancel()
        await #expect(throws: CancellationError.self) {
            try await running.value
        }
    }

    @Test func testRetinaBackedBasemapIsScaledToTheRequestedPixelSize() throws {
        let size = CGSize(width: 200, height: 100)

        let image = try MapSnapshotOverlayComposer.compose(
            basemap: makeImage(width: 400, height: 200),
            size: size,
            routes: [],
            markers: [],
            converter: LinearMapCoordinateConverter(routes: [], size: size)
        ).cgImage

        #expect(image.width == 200)
        #expect(image.height == 100)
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

/// Never contacts Apple's map service: it keeps the completion handler and
/// answers it when cancelled.
private final class OfflineSnapshotter: MKMapSnapshotter {
    private let onStart: @Sendable () -> Void
    private var completion: CompletionHandler?

    init(onStart: @escaping @Sendable () -> Void) {
        self.onStart = onStart
        super.init(options: Options())
    }

    override func start(with queue: DispatchQueue, completionHandler: @escaping CompletionHandler) {
        completion = completionHandler
        onStart()
    }

    override func cancel() {
        completion?(nil, CocoaError(.userCancelled))
        completion = nil
    }
}
