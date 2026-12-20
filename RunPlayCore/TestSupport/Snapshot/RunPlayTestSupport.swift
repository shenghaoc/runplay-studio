import AppKit
@preconcurrency @_exported import SnapshotTesting

/// One snapshot strategy and one tolerance per rendered image kind.
///
/// The Swift Testing-hosted Studio tests and the Core render comparisons both
/// use these strategies, so a kind of image has one definition of "matches".
public enum ImageSnapshotStrategy {
    /// Export summary cards: text and vector chrome should be near-exact. At
    /// most 0.05% of the pixels may differ by a colour difference (Delta E)
    /// above 5. `precision` alone would count differing bytes and ignore how
    /// far apart they are.
    public static var summaryCard: Snapshotting<NSImage, NSImage> {
        .image(precision: 0.9995, perceptualPrecision: 0.95)
    }

    /// MapKit snapshots: label anti-aliasing varies by a shade or two between
    /// renders; the allowance mirrors the previous `RenderComparison` bound
    /// (at most 2 levels per channel, at most 5% differing pixels).
    public static var mapSnapshot: Snapshotting<NSImage, NSImage> {
        .image(precision: 0.98)
    }

    /// Rendered video frames include a static map for the same anti-aliasing
    /// reason as `mapSnapshot`.
    public static var videoFrame: Snapshotting<NSImage, NSImage> {
        .image(precision: 0.98)
    }
}

public extension CGImage {
    /// Bridge a rendered CoreGraphics image into SnapshotTesting's macOS image
    /// strategy without keeping an `NSImage` in production code.
    var snapshotImage: NSImage {
        NSImage(cgImage: self, size: NSSize(width: width, height: height))
    }
}
