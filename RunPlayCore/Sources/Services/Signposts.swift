import os

/// Signposters for Instruments' Points of Interest and os_signpost tracks.
///
/// Same subsystem as Studio's `Signposts`, so one trace filter shows both
/// modules. Platform cannot depend on Studio, so it keeps this copy.
enum Signposts {
    /// Matches `PRODUCT_BUNDLE_IDENTIFIER` in
    /// `RunPlayStudio/Configuration/RunPlayStudio.xcconfig`.
    static let subsystem = "com.shenghaoc.runplay-studio"

    /// Video export: one `export` interval per file, and per frame one
    /// `render` and one `append` interval. `append` includes the wait for
    /// the writer input.
    static let export = OSSignposter(subsystem: subsystem, category: "export")
}
