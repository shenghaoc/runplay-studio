import CoreGraphics
import Foundation

/// Appearance for a map snapshot request (resolved Light/Dark only).
public enum WorkoutMapSnapshotAppearance: String, Hashable, Sendable {
    case light
    case dark

    public init(_ appearance: PNGSummaryExportAppearance) {
        switch appearance {
        case .light: self = .light
        case .dark: self = .dark
        }
    }
}

/// Errors from map snapshot generation.
public enum WorkoutMapSnapshotError: Error, LocalizedError, Sendable, Equatable {
    case emptyRoute
    case invalidRegion
    case snapshotFailed(String)
    case cancelled
    case compositionFailed(String)
    case unsupportedEnvironment(String)

    public var errorDescription: String? {
        switch self {
        case .emptyRoute:
            return coreLocalized("No usable route coordinates for a map snapshot.")
        case .invalidRegion:
            return coreLocalized("Could not plan a valid map region for this route.")
        case .snapshotFailed(let detail):
            return coreLocalized("Map imagery unavailable: \(detail)")
        case .cancelled:
            return coreLocalized("Map snapshot cancelled.")
        case .compositionFailed(let detail):
            return coreLocalized("Could not draw route on map: \(detail)")
        case .unsupportedEnvironment(let detail):
            return coreLocalized("Map snapshot is unavailable: \(detail)")
        }
    }
}

/// Request for a composited workout map snapshot.
public struct WorkoutMapSnapshotRequest: Sendable {
    public let size: CGSize
    public let appearance: WorkoutMapSnapshotAppearance
    public let routes: [RouteMapLine]
    public let markers: [RouteMapMarker]
    public let lineWidth: CGFloat

    public init(
        size: CGSize,
        appearance: WorkoutMapSnapshotAppearance,
        routes: [RouteMapLine],
        markers: [RouteMapMarker],
        lineWidth: CGFloat = 5
    ) {
        self.size = size
        self.appearance = appearance
        self.routes = routes
        self.markers = markers
        self.lineWidth = lineWidth
    }
}

/// Platform image result suitable for Studio presentation.
///
/// Uses CGImage so results can cross actor boundaries without capturing
/// non-Sendable AppKit state beyond an unchecked image wrapper.
public struct WorkoutMapSnapshotResult: @unchecked Sendable {
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let containsNoDataLines: Bool

    public init(cgImage: CGImage, containsNoDataLines: Bool = false) {
        self.cgImage = cgImage
        self.pixelWidth = cgImage.width
        self.pixelHeight = cgImage.height
        self.containsNoDataLines = containsNoDataLines
    }
}

/// Converts geographic coordinates into snapshot image pixel points.
///
/// Points use the AppKit/Core Graphics bottom-left origin convention.
public protocol MapCoordinateConverting: Sendable {
    func point(for coordinate: RouteMapCoordinate) -> CGPoint
}

/// Service that produces a basemap + composited route image.
public protocol WorkoutMapSnapshotting: Sendable {
    func makeSnapshot(request: WorkoutMapSnapshotRequest) async throws -> WorkoutMapSnapshotResult
}
