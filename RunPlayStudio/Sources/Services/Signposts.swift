import os

/// Signposters for Instruments' Points of Interest and os_signpost tracks.
///
/// One subsystem (the app's bundle identifier) and one category per area, so
/// a trace filters to a single area. Signposts have no behaviour of their own:
/// when no tool records them, each call costs a few instructions.
///
/// Platform keeps its own `Signposts` (category `export`) because it cannot
/// depend on Studio. RunPlayCore and RunPlayEngine have none: Core builds on
/// Linux, where `os` does not exist, so Studio wraps its calls into Core.
enum Signposts {
    /// Matches `PRODUCT_BUNDLE_IDENTIFIER` in
    /// `RunPlayStudio/Configuration/RunPlayStudio.xcconfig`.
    static let subsystem = "com.shenghaoc.runplay-studio"

    /// Replay ticks (`tick` events) and `syncFromEngine` intervals.
    static let replay = OSSignposter(subsystem: subsystem, category: "replay")

    /// Chart data rebuilds (`refreshChartData` intervals).
    static let charts = OSSignposter(subsystem: subsystem, category: "charts")

    /// Library loads from the store actor (`loadLibrary` intervals), single runs
    /// read from it (`openWorkout` intervals), heatmap builds (`buildHeatmap`
    /// intervals), and batch imports into it (`batchImport` intervals).
    static let library = OSSignposter(subsystem: subsystem, category: "library")

    /// Runs one batch import inside a `batchImport` interval.
    static func batchImport<Report>(
        itemCount: Int,
        isolation: isolated (any Actor)? = #isolation,
        perform: () async throws -> Report
    ) async rethrows -> Report {
        let interval = library.beginInterval("batchImport", "\(itemCount) items")
        defer { library.endInterval("batchImport", interval) }
        return try await perform()
    }
}
