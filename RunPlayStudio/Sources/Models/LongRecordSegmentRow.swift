import Foundation
import RunPlayCore

/// Segment-panel rows contributed by a run's long record windows (1 mile and
/// up). Extracted as a pure function so the row identity and ordering rules
/// are unit-testable without rendering the view.
enum LongRecordSegmentRow {

    /// Display priority of the first long record window, after the five
    /// detected segment kinds (1...5).
    static let firstDisplayPriority = 6

    static func rows(for records: WorkoutPersonalRecords?) -> [SegmentHighlight] {
        guard let records else { return [] }
        // Shortest window first, one display priority each: a shared priority
        // would leave their order to a sort that is not guaranteed stable.
        let windows = records.windows
            .filter(\.category.isLongRecordWindow)
            .sorted {
                ($0.category.nominalWindowDistanceMeters ?? 0)
                    < ($1.category.nominalWindowDistanceMeters ?? 0)
            }
        return windows.enumerated().map { offset, window in
            SegmentHighlight(
                // The stored window id, so a row keeps one identity across
                // body evaluations. A fresh UUID per evaluation re-creates
                // the ForEach rows on every replay tick and drops the panel
                // selection.
                id: window.id,
                type: .custom,
                title: window.category.displayName,
                subtitle: DisplayFormatter.formatPace(window.paceSecondsPerKilometer),
                startDistanceMeters: window.startDistanceMeters,
                endDistanceMeters: window.endDistanceMeters,
                startElapsedSeconds: window.startElapsedSeconds,
                endElapsedSeconds: window.endElapsedSeconds,
                durationSeconds: window.elapsedSeconds,
                distanceMeters: window.endDistanceMeters - window.startDistanceMeters,
                paceSecondsPerKilometer: window.paceSecondsPerKilometer,
                averageHeartRate: window.averageHeartRateBPM,
                sourcePointRange: window.sourcePointRange,
                displayPriority: firstDisplayPriority + offset
            )
        }
    }
}
