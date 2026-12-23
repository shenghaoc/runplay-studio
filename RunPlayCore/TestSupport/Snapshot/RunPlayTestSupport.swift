import AppKit
@preconcurrency @_exported import SnapshotTesting

/// One snapshot strategy and one tolerance per rendered image kind.
///
/// The Swift Testing-hosted Studio tests and the Core render comparisons both
/// use these strategies, so a kind of image has one definition of "matches".
///
/// They compare `NSImage` because SnapshotTesting 1.19.7 offers no other image
/// type on macOS: it has no `CGImage` strategy, its SwiftUI `View` strategy is
/// iOS and tvOS only, and its `NSView`, `CALayer` and `CGPath` image
/// strategies also produce an `NSImage`.
public enum ImageSnapshotStrategy {
    /// Export summary cards: text and vector chrome should be near-exact. At
    /// most 0.05% of the pixels may differ by a colour difference (Delta E)
    /// above 5. `precision` alone would count differing bytes and ignore how
    /// far apart they are.
    public static var summaryCard: Snapshotting<NSImage, NSImage> {
        .image(precision: 0.9995, perceptualPrecision: 0.95)
    }

    /// Our route overlay on a fixed synthetic basemap: exact, because Core
    /// Graphics draws the same input to the same pixels. Apple's own basemap
    /// is never rendered in a test.
    public static var mapSnapshot: Snapshotting<NSImage, NSImage> {
        .image(precision: 1)
    }

    /// Video frames drawn over a synthetic static map: exact, for the same
    /// reason as `mapSnapshot`.
    public static var videoFrame: Snapshotting<NSImage, NSImage> {
        .image(precision: 1)
    }
}

public extension CGImage {
    /// Bridge a rendered CoreGraphics image into SnapshotTesting's macOS image
    /// strategy without keeping an `NSImage` in production code.
    var snapshotImage: NSImage {
        NSImage(cgImage: self, size: NSSize(width: width, height: height))
    }
}
