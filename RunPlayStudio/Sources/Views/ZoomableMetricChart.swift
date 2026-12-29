import Charts
import RunPlayCore
import SwiftUI

/// A metric's distance chart with the replay position over it. A pinch zooms
/// it, two fingers scroll it, and a click or a drag moves the replay.
///
/// A replay tick runs this body, but not that of `series`.
struct ZoomableMetricChart: View {
    let series: MetricSeriesChart
    let viewport: MetricChartViewport
    /// The replay position, in metres.
    let currentDistance: Double
    let totalDistance: Double
    /// The metric's value at the replay position.
    let valueLabel: String
    let onSeek: ((Double) -> Void)?

    @State private var isDragging = false
    @State private var dragDistance: Double?
    /// Each counts one kind of `ChartScrubFeedback`; a change plays it.
    @State private var kilometreCrossings = 0
    @State private var endSnaps = 0
    /// The visible plot in the chart's own space.
    @State private var plotFrame = CGRect.zero
    /// SwiftUI resets it also when it cancels the pinch, which `onEnded` does
    /// not report.
    @GestureState private var isPinching = false

    var body: some View {
        let zoom = viewport.zoom
        var series = series
        series.detail = zoom.detail
        return series
            .equatable()
            .chartScrollableAxes(zoom.isZoomed ? .horizontal : [])
            .chartXVisibleDomain(length: zoom.isZoomed ? zoom.length : series.xDomain.upperBound)
            .chartScrollPosition(x: scrollPosition)
            .onScrollPhaseChange { _, phase in
                if phase.isScrolling { viewport.begin(.scroll) } else { viewport.end(.scroll) }
            }
            .chartOverlay { proxy in positionLayer(proxy) }
            // On the chart and not in its overlay, which would take
            // two-finger scrolling away from the chart.
            .contentShape(Rectangle())
            .gesture(dragToSeek)
            .simultaneousGesture(pinchToZoom)
            .onChange(of: isPinching) { _, isPinching in
                if !isPinching { viewport.endPinch() }
            }
            .sensoryFeedback(.levelChange, trigger: kilometreCrossings)
            .sensoryFeedback(.alignment, trigger: endSnaps)
    }

    private var scrollPosition: Binding<Double> {
        // Read here, so that a move by the app redraws the chart at the new start.
        _ = viewport.moveCount
        return Binding(get: { viewport.start }, set: { viewport.start = $0 })
    }

    /// The position cursor over the chart.
    @ViewBuilder
    private func positionLayer(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Color.clear
                .onChange(of: proxy.plotContainerFrame.map { geometry[$0] }, initial: true) { _, frame in
                    plotFrame = frame ?? .zero
                }
        }
        .allowsHitTesting(false)
        MetricChartCursor(
            proxy: proxy,
            distanceMeters: isDragging ? (dragDistance ?? currentDistance) : currentDistance,
            isDragging: isDragging,
            label: valueLabel
        )
    }

    private func distance(atX x: CGFloat) -> Double? {
        viewport.zoom.distance(
            atX: x, plotMinX: plotFrame.minX, plotWidth: plotFrame.width, from: viewport.start
        )
    }

    // MARK: - Pinch

    private var pinchToZoom: some Gesture {
        MagnifyGesture()
            .updating($isPinching) { _, isPinching, _ in isPinching = true }
            .onChanged { value in
                guard let anchor = distance(atX: value.startLocation.x) else { return }
                viewport.pinch(by: value.magnification, keeping: anchor)
            }
    }

    // MARK: - Drag

    private var dragToSeek: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { handleDrag(atX: $0.location.x) }
            .onEnded { _ in handleDragEnd() }
    }

    private func handleDrag(atX x: CGFloat) {
        // A drag past an edge of the plot stops at that edge.
        guard let positionKm = distance(atX: x),
              let distance = ChartSelectionMapper.distanceForChartPosition(
                  positionKm: positionKm, totalDistanceMeters: totalDistance
              )
        else { return }

        switch ChartScrubFeedback.event(from: dragDistance, to: distance, totalDistanceMeters: totalDistance) {
        case .kilometre: kilometreCrossings += 1
        case .snap: endSnaps += 1
        case nil: break
        }
        viewport.begin(.drag)
        isDragging = true
        dragDistance = distance

        onSeek?(distance)
    }

    private func handleDragEnd() {
        viewport.end(.drag)
        isDragging = false
        dragDistance = nil
    }
}

/// Zoom In, Zoom Out and Show Whole Run, for a user without a trackpad.
struct MetricChartZoomButtons: View {
    let viewport: MetricChartViewport

    var body: some View {
        ControlGroup {
            Button("Zoom In", systemImage: "plus.magnifyingglass") { viewport.changeZoom(by: 2) }
                .help("Zoom In")
                .disabled(!viewport.zoom.canZoomIn)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { viewport.changeZoom(by: 0.5) }
                .help("Zoom Out")
                .disabled(!viewport.zoom.isZoomed)
            Button("Show Whole Run", systemImage: "arrow.left.and.right") { viewport.zoomOutToWholeRun() }
                .help("Show Whole Run")
                .disabled(!viewport.zoom.isZoomed)
        }
        .labelStyle(.iconOnly)
        .fixedSize()
    }
}
