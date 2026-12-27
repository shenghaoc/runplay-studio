import AppKit
import Foundation
import MapKit
import Synchronization

/// MapKit-backed snapshotter that composites app route overlays manually.
public struct MapKitWorkoutMapSnapshotter: WorkoutMapSnapshotting, Sendable {
    public init() {}

    public func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult {
        try Task.checkCancellation()

        let mapRect = try MapSnapshotRegionPlanner.validatedMapRect(
            routes: request.routes,
            markers: request.markers,
            imageSize: request.size
        )

        let options = Self.makeSnapshotOptions(request: request, mapRect: mapRect)

        let holder = MapKitSnapshotterSession<WorkoutMapSnapshotResult>(
            snapshotter: MKMapSnapshotter(options: options)
        ) { snapshot, isCancelled in
            let converter = ImmediateCoordinateConverter(snapshot: snapshot)
            return try MapSnapshotOverlayComposer.compose(
                basemap: snapshot.takeCGImage(),
                size: request.size,
                routes: request.routes,
                markers: request.markers,
                converter: converter,
                lineWidth: request.lineWidth,
                isCancelled: isCancelled
            )
        }
        do {
            return try await withTaskCancellationHandler {
                try await holder.start()
            } onCancel: {
                holder.cancel()
            }
        } catch is CancellationError {
            throw WorkoutMapSnapshotError.cancelled
        }
    }

    static func makeSnapshotOptions(
        request: WorkoutMapSnapshotRequest,
        mapRect: MKMapRect
    ) -> MKMapSnapshotter.Options {
        let options = MKMapSnapshotter.Options()
        // The returned image can have more pixels than this. The overlay
        // composer scales it to these exact pixel dimensions.
        options.size = CGSize(width: request.size.width, height: request.size.height)
        options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat)
        // `appearance` is the only light or dark setting that
        // `MKMapSnapshotter.Options` has on macOS: `traitCollection` is
        // unavailable there, and `MKStandardMapConfiguration` has none.
        options.appearance = NSAppearance(
            named: request.appearance == .dark ? .darkAqua : .aqua
        )

        // Explicit top-down camera — never export pitched 3D.
        let center = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate
        let metersPerMapPoint = max(MKMetersPerMapPointAtLatitude(center.latitude), 0.000_001)
        let spanMeters = max(mapRect.size.width, mapRect.size.height) * metersPerMapPoint
        let camera = MKMapCamera(
            lookingAtCenter: center,
            fromDistance: max(spanMeters * 1.35, 500),
            pitch: 0,
            heading: 0
        )
        options.camera = camera

        // Setting the camera recalculates the visible region. Apply the
        // planner's padded/aspect-correct rect last so it remains authoritative.
        options.mapRect = mapRect
        return options
    }
}

/// Shared one-shot MapKit snapshot session. It centralizes cancellation and
/// error normalization while allowing each consumer to synchronously capture
/// snapshot-coordinate data before MapKit releases its live snapshot object.
///
/// `MKMapSnapshotter` is not `Sendable`, so it lives inside the mutex with
/// the cancellation flag until `cancel()` takes it out. That is also why the session uses the
/// completion-handler `start(with:completionHandler:)` rather than MapKit's
/// async `start()`: cancelling the async call would need the snapshotter in
/// a `@Sendable` cancellation handler, outside any lock.
final class MapKitSnapshotterSession<Output: Sendable>: Sendable {
    typealias Transform = @Sendable (
        MKMapSnapshotter.Snapshot,
        @escaping @Sendable () -> Bool
    ) throws -> Output

    private struct State {
        /// Nil once `cancel()` has taken the snapshotter out.
        var snapshotter: MKMapSnapshotter?
        var didCancel = false
    }

    private let state: Mutex<State>
    private let transform: Transform

    init(snapshotter: sending MKMapSnapshotter, transform: @escaping Transform) {
        self.state = Mutex(State(snapshotter: snapshotter))
        self.transform = transform
    }

    func cancel() {
        // MapKit may run the completion handler inside `cancel()`, and the
        // handler takes the lock, so the snapshotter leaves the lock first.
        let snapshotter = state.withLock { state in
            let taken = state.snapshotter
            state = State(snapshotter: nil, didCancel: true)
            return taken
        }
        snapshotter?.cancel()
    }

    private func cancellationRequested() -> Bool {
        state.withLock { $0.didCancel }
    }

    func start() async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            // MapKit runs the handler later on the given queue, never inside
            // this call, so the handler's own lock reads cannot deadlock.
            state.withLock { state in
                guard let snapshotter = state.snapshotter else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                snapshotter.start(with: DispatchQueue.global(qos: .userInitiated)) { snap, error in
                    if self.cancellationRequested() {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    if let error {
                        let nsError = error as NSError
                        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(
                                throwing: WorkoutMapSnapshotError.snapshotFailed(error.localizedDescription)
                            )
                        }
                        return
                    }

                    guard let snap else {
                        continuation.resume(
                            throwing: WorkoutMapSnapshotError.snapshotFailed(
                                coreLocalized("Snapshot returned no image")
                            )
                        )
                        return
                    }

                    do {
                        let result = try self.transform(
                            snap,
                            { self.cancellationRequested() }
                        )
                        continuation.resume(returning: result)
                    } catch is CancellationError {
                        continuation.resume(throwing: CancellationError())
                    } catch let snapshotError as WorkoutMapSnapshotError {
                        continuation.resume(throwing: snapshotError)
                    } catch {
                        continuation.resume(
                            throwing: WorkoutMapSnapshotError.compositionFailed(error.localizedDescription)
                        )
                    }
                }
            }
        }
    }
}

/// Take the snapshot's CGImage immediately while the live snapshot is still
/// valid on the snapshot queue.
extension MKMapSnapshotter.Snapshot {
    func takeCGImage() throws -> CGImage {
        // On macOS the snapshot's only image property is an `NSImage`.
        var proposedRect = CGRect(origin: .zero, size: image.size)
        guard let image = unsafe image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            throw WorkoutMapSnapshotError.compositionFailed(
                coreLocalized("Could not obtain basemap CGImage")
            )
        }
        return image
    }
}

/// Converts coordinates using a live snapshot; used only on the snapshot queue.
/// `@unchecked Sendable` only bridges `MKMapSnapshotter.Snapshot`'s missing SDK annotation.
struct ImmediateCoordinateConverter: MapCoordinateConverting, @unchecked Sendable {
    let snapshot: MKMapSnapshotter.Snapshot

    func point(for coordinate: RouteMapCoordinate) -> CGPoint {
        let nsPoint = snapshot.point(for: coordinate.mapKitCoordinate)
        return CGPoint(x: nsPoint.x, y: nsPoint.y)
    }
}
