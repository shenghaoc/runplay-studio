import Foundation
import Observation
import RunPlayCore

/// Which part of the run a distance chart shows, and what moves it: a pinch,
/// a button, a scroll, a distance that the user asks for, or the replay.
/// Distances are in kilometres.
@Observable
final class MetricChartViewport {
    /// What the user does to the chart. The chart does not follow the replay
    /// meanwhile.
    enum Interaction {
        case scroll, drag, pinch
    }

    private(set) var zoom = MetricChartZoom(total: 0)
    /// Counts the times that the app moved the chart, which redraws it.
    private(set) var moveCount = 0
    /// Where the zoomed chart starts. Not observed: a scroll must not lay the
    /// chart out again.
    @ObservationIgnored var start = 0.0

    @ObservationIgnored private var replayPosition = 0.0
    @ObservationIgnored private var interactions: Set<Interaction> = []
    /// The last replay position that was visible during the interactions.
    @ObservationIgnored private var lastShownPosition: Double?
    /// The zoom at the start of a pinch.
    @ObservationIgnored private var pinchFactor: Double?

    /// Shows the whole of a run.
    func showRun(ofLength total: Double, replayPosition: Double) {
        zoom = MetricChartZoom(total: total)
        start = 0
        self.replayPosition = replayPosition
        lastShownPosition = nil
    }

    // MARK: - Replay

    /// Follows a replay that leaves the visible part.
    func replayMoved(to position: Double) {
        let previous = replayPosition
        replayPosition = position
        if interactions.isEmpty {
            move(to: zoom.startFollowing(from: previous, to: position, start: start))
        } else if zoom.shows(position, from: start) {
            lastShownPosition = position
        }
    }

    /// Shows a position that the user asked for by its distance.
    func reveal(_ position: Double) {
        guard zoom.isZoomed else { return }
        move(to: zoom.startRevealing(position, start: start))
    }

    private func move(to newStart: Double?) {
        guard let newStart else { return }
        start = newStart
        moveCount += 1
    }

    // MARK: - Interactions

    func begin(_ interaction: Interaction) {
        if interactions.isEmpty {
            lastShownPosition = zoom.shows(replayPosition, from: start) ? replayPosition : nil
        }
        interactions.insert(interaction)
    }

    /// Follows a replay that left the visible part during the interactions.
    /// When the user moved the chart away from the replay, the place where it
    /// was last seen is out of sight too, and the chart stays.
    func end(_ interaction: Interaction) {
        guard interactions.remove(interaction) != nil, interactions.isEmpty,
              let lastShownPosition, !zoom.shows(replayPosition, from: start)
        else { return }
        move(to: zoom.startFollowing(from: lastShownPosition, to: replayPosition, start: start))
    }

    // MARK: - Zoom

    /// Zooms to `magnification` times the zoom at the start of the pinch.
    func pinch(by magnification: Double, keeping anchor: Double) {
        begin(.pinch)
        let factor = pinchFactor ?? zoom.factor
        pinchFactor = factor
        setZoom(factor * magnification, keeping: anchor)
    }

    func endPinch() {
        pinchFactor = nil
        end(.pinch)
    }

    /// Zooms around the replay position, or around the middle when that is out
    /// of sight.
    func changeZoom(by step: Double) {
        let visible = zoom.visible(from: start)
        let isShown = replayPosition > 0 && visible.contains(replayPosition)
        setZoom(
            zoom.factor * step,
            keeping: isShown ? replayPosition : (visible.lowerBound + visible.upperBound) / 2
        )
    }

    func zoomOutToWholeRun() {
        setZoom(1, keeping: 0)
    }

    /// The length and the start change in one update. Swift Charts draws one
    /// frame at the wrong place when only the length changes.
    private func setZoom(_ factor: Double, keeping anchor: Double) {
        start = zoom.zoom(to: factor, keeping: anchor, from: start)
    }
}

/// Changes with the run, and not when its elevation is corrected.
struct MetricChartRunShape: Equatable {
    let firstPoint: UUID?
    let distance: Double

    init(_ points: [RoutePoint]) {
        firstPoint = points.first?.id
        distance = points.last?.distanceFromStartMeters ?? 0
    }
}
