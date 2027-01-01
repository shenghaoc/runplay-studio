import Foundation

/// The part of the run that a distance chart shows. Distances are in
/// kilometres.
nonisolated struct MetricChartZoom: Equatable {
    static let maximumFactor = 16.0
    /// The chart never shows less than this.
    static let minimumLength = 0.1
    /// One millimetre. Rounding can put a position at an edge just outside.
    private static let edgeTolerance = 1e-6

    let total: Double
    /// 1 shows the whole run.
    private(set) var factor = 1.0

    init(total: Double) { self.total = total }

    var length: Double { total / factor }
    var isZoomed: Bool { factor > 1 }
    var canZoomIn: Bool { factor < limit }

    private var limit: Double { min(max(total / Self.minimumLength, 1), Self.maximumFactor) }

    /// How much finer than the whole run the series is thinned. It doubles, so
    /// a pinch does not thin the series at each step, and it stops at 8, which
    /// bounds the points that Swift Charts lays out. A run recorded each second
    /// for four hours then has all its points.
    var detail: Int { [1, 2, 4, 8].first { Double($0) >= factor } ?? 8 }

    /// The visible distances when they start at `start`.
    func visible(from start: Double) -> ClosedRange<Double> {
        let start = clamped(start)
        return start...(start + length)
    }

    /// Whether `distance` is in the visible part or at its edge.
    func shows(_ distance: Double, from start: Double) -> Bool {
        let visible = visible(from: start)
        return distance >= visible.lowerBound - Self.edgeTolerance
            && distance <= visible.upperBound + Self.edgeTolerance
    }

    /// The nearest start that keeps the visible part inside the run.
    func clamped(_ start: Double) -> Double { min(max(start, 0), total - length) }

    /// Zooms to `newFactor` and returns the new start, so that `anchor` stays
    /// where it is in the plot.
    mutating func zoom(to newFactor: Double, keeping anchor: Double, from start: Double) -> Double {
        let place = (anchor - clamped(start)) / length
        factor = newFactor.isFinite ? min(max(newFactor, 1), limit) : 1
        return clamped(anchor - place * length)
    }

    /// The distance at `x` in a plot from `plotMinX` on. Past an edge it is
    /// the distance at that edge.
    func distance(atX x: Double, plotMinX: Double, plotWidth: Double, from start: Double) -> Double? {
        guard plotWidth > 0, x.isFinite else { return nil }
        let place = min(max((x - plotMinX) / plotWidth, 0), 1)
        return clamped(start) + place * length
    }

    /// The new start when a move of the replay from `previous` to `current`
    /// leaves the visible part, or nil. When the user has scrolled the replay
    /// position out of sight, the chart stays where it is.
    func startFollowing(from previous: Double, to current: Double, start: Double) -> Double? {
        guard isZoomed, shows(previous, from: start) else { return nil }
        return startRevealing(current, start: start)
    }

    /// The start that shows `distance` near the leading edge, or nil when it
    /// is visible already.
    func startRevealing(_ distance: Double, start: Double) -> Double? {
        visible(from: start).contains(distance) ? nil : clamped(distance - length * 0.1)
    }
}
