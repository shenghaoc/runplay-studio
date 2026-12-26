import Foundation

/// What the trackpad says while the user drags along a metric chart.
///
/// Only a drag gives feedback. Replay moves the same position 30 times a
/// second, and it never comes through here.
nonisolated enum ChartScrubFeedback: Equatable, Sendable {
    /// The drag crossed a whole kilometre of the run.
    case kilometre
    /// The position stopped at the start or at the finish of the run.
    case snap

    /// The feedback for a drag that moved the position from `previous` to
    /// `current`. The first position of a drag has no `previous` and gives
    /// none.
    static func event(
        from previous: Double?,
        to current: Double,
        totalDistanceMeters: Double
    ) -> ChartScrubFeedback? {
        guard let previous, previous.isFinite, current.isFinite, totalDistanceMeters > 0,
              previous != current
        else { return nil }
        if current <= 0 || current >= totalDistanceMeters {
            return .snap
        }
        let crossed = (previous / 1_000).rounded(.down) != (current / 1_000).rounded(.down)
        return crossed ? .kilometre : nil
    }
}
