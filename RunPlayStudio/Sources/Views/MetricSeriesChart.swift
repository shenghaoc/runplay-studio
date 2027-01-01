import Accelerate
import Charts
import RunPlayCore
import SwiftUI

/// The distance chart's x domain, in kilometres: the whole workout.
///
/// It is fixed so that nothing drawn at the replay position can widen it. With
/// the position's label drawn as a mark's annotation, an automatic domain would
/// grow to fit it, put negative kilometres on the axis and lay the series out
/// again on each tick.
enum MetricChartXDomain {
    static func kilometers(totalDistanceMeters: Double) -> ClosedRange<Double> {
        let kilometers = totalDistanceMeters / 1_000
        return 0...(kilometers.isFinite ? max(kilometers, 0.001) : 0.001)
    }
}

extension MetricChartDataPoint {
    /// How the line through this point is drawn. It is the same for every
    /// point of a series.
    var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: 2, dash: dashed ? [5, 3] : [])
    }
}

/// The metric's series over distance, without the replay position.
///
/// Every input is a value that changes with the data, the metric or the
/// highlight, never with a replay tick, so a tick does not run this body and
/// Swift Charts keeps the series it has laid out. The series is thinned to the
/// chart's width here for the same reason. The position is drawn over the
/// chart by `MetricChartCursor`. The zoom's visible part is set around this
/// view, so scrolling does not run this body either.
struct MetricSeriesChart: View, Equatable {
    /// The whole series.
    let points: [MetricChartDataPoint]
    let metric: MetricsChartView.MetricType
    /// Held heart-rate readings are drawn as the steps the source reported.
    let usesStepInterpolation: Bool
    let xDomain: ClosedRange<Double>
    /// Cumulative-distance window emphasized as a translucent band.
    let highlightedRangeMeters: ClosedRange<Double>?
    /// How many times finer than the whole run the series is thinned.
    var detail = 1

    var body: some View {
        MetricChartColumnsReader { columns in
            chart(MetricChartDownsampler.downsample(points, xDomain: xDomain, columns: columns * detail))
        }
    }

    private func chart(_ plotted: [MetricChartDataPoint]) -> some View {
        // Resolved once per pass: the chart reads it for every plotted point.
        let metricName = metric.displayName
        let color = metric.chartColor
        let interpolation: InterpolationMethod = usesStepInterpolation ? .stepEnd : .catmullRom
        return Chart {
            // Vectorized plots: one area and one line for the whole series,
            // split into the continuous runs by `seriesID`.
            AreaPlot(
                plotted,
                x: .value("Distance (km)", \.distanceKm),
                y: .value(metricName, \.value),
                series: .value("Continuous route", \.seriesID),
                // The standard method adds up the points that share a
                // distance, which a standstill has many of.
                stacking: .unstacked
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [color.opacity(0.15), color.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .interpolationMethod(interpolation)

            LinePlot(
                plotted,
                x: .value("Distance (km)", \.distanceKm),
                y: .value(metricName, \.value),
                series: .value("Continuous route", \.seriesID)
            )
            .lineStyle(\.strokeStyle)
            .foregroundStyle(color)
            .interpolationMethod(interpolation)

            // Highlighted record-window band. Decorative emphasis of a
            // distance range; the spoken summary and current-value readout
            // remain the accessibility surface.
            if let highlight = highlightedRangeMeters,
               let yRange = highlightYRange {
                RectangleMark(
                    xStart: .value("Highlight start", highlight.lowerBound / 1000),
                    xEnd: .value("Highlight end", highlight.upperBound / 1000),
                    yStart: .value("Highlight y start", yRange.lowerBound),
                    yEnd: .value("Highlight y end", yRange.upperBound)
                )
                .foregroundStyle(AppDesign.primaryBlue.opacity(0.08))
                .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: xDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisValueLabel {
                    if let km = value.as(Double.self) {
                        Text(DistanceAxisLabel.text(kilometers: km))
                    }
                }
                AxisGridLine()
                    .foregroundStyle(.quaternary)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel {
                    Text(metric.axisLabel(value.as(Double.self) ?? 0))
                }
                AxisGridLine()
                    .foregroundStyle(.quaternary)
            }
        }
    }

    /// Vertical span for the highlight band: the current metric's data range
    /// padded so the band always covers the plotted area without distorting
    /// the y domain.
    private var highlightYRange: ClosedRange<Double>? {
        let values = points.map(\.value).filter { $0.isFinite }
        guard let (minimum, maximum) = vDSP.bounds(values), maximum > minimum else {
            return nil
        }
        let padding = (maximum - minimum) * 0.05
        return (minimum - padding)...(maximum + padding)
    }
}

/// The numbers on a chart axis.
enum AxisTickLabel {
    /// The fewest decimals, from `minimum` to two, that show `value` exactly;
    /// two for a value that needs more. Whole numbers alone would give marks
    /// less than one apart the same label.
    static func decimals(for value: Double, minimum: Int = 0) -> Int {
        (minimum...2).first { digits in
            let scaled = value * pow(10, Double(digits))
            return abs(scaled - scaled.rounded()) < 1e-6
        } ?? 2
    }

    /// `value` with the decimals it needs, in the locale's digits and
    /// separators.
    static func number(_ value: Double, minimumDecimals: Int = 0, locale: Locale? = nil) -> String {
        DisplayFormatter.formatDecimal(
            value, fractionDigits: decimals(for: value, minimum: minimumDecimals), locale: locale
        )
    }
}

/// The tick labels of a distance axis.
enum DistanceAxisLabel {
    /// Whole kilometres without decimals, and the marks between them, which a
    /// short run has, with the decimals they need.
    static func text(kilometers: Double, locale: Locale? = nil) -> String {
        DisplayFormatter.formatKilometers(
            kilometers * 1_000, fractionDigits: AxisTickLabel.decimals(for: kilometers), locale: locale
        )
    }
}

/// Gives `content` the number of columns the chart is wide enough to show.
private struct MetricChartColumnsReader<Content: View>: View {
    @ViewBuilder let content: (Int) -> Content
    @State private var columns = MetricChartDownsampler.defaultColumns

    var body: some View {
        content(columns)
            .onGeometryChange(for: Int.self) { geometry in
                MetricChartDownsampler.columns(forWidth: geometry.size.width)
            } action: { newColumns in
                columns = newColumns
            }
    }
}

/// The replay or drag position over the chart: a dashed rule with its value.
///
/// It is drawn in the chart's overlay rather than as a mark, so moving it
/// leaves the chart's content alone. It is hidden from Accessibility: the
/// current value is in the readout beside the metric picker and in the chart's
/// spoken summary.
struct MetricChartCursor: View {
    let proxy: ChartProxy
    let distanceMeters: Double
    let isDragging: Bool
    let label: String

    /// Space between the label and the top of the plot.
    nonisolated private static let labelGap: CGFloat = 4

    /// The label's leading edge inside a plot `plotWidth` wide: centred on the
    /// rule, but kept within the plot at its ends.
    nonisolated static func labelLeading(ruleX: CGFloat, labelWidth: CGFloat, plotWidth: CGFloat) -> CGFloat {
        min(max(ruleX - labelWidth / 2, 0), max(plotWidth - labelWidth, 0))
    }

    var body: some View {
        GeometryReader { geometry in
            if distanceMeters > 0,
               let anchor = proxy.plotFrame,
               let container = proxy.plotContainerFrame.map({ geometry[$0] }),
               let position = proxy.position(forX: distanceMeters / 1_000) {
                // The plot is wider than its container when the chart is
                // zoomed, and it moves when the chart scrolls.
                let ruleX = geometry[anchor].minX + position - container.minX
                if (0...container.width).contains(ruleX) {
                    cursor(plot: container, ruleX: ruleX)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cursor(plot: CGRect, ruleX: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: plot.minX + ruleX, y: plot.minY))
            path.addLine(to: CGPoint(x: plot.minX + ruleX, y: plot.maxY))
        }
        .stroke(
            isDragging ? AppDesign.comparisonOrange : AppDesign.warmYellow,
            style: StrokeStyle(lineWidth: isDragging ? 2.5 : 1.5, dash: [6, 4])
        )
        // An overlay, so the label above the plot does not change the size
        // the rule is drawn in.
        .overlay(alignment: .topLeading) {
            Text(label)
                .font(AppDesign.Typography.compactMetric)
                .padding(.horizontal, AppDesign.Spacing.small)
                .padding(.vertical, AppDesign.Spacing.xxSmall)
                .background(Capsule().fill(.ultraThinMaterial))
                .fixedSize()
                .alignmentGuide(.leading) { dimensions in
                    -(plot.minX + Self.labelLeading(ruleX: ruleX, labelWidth: dimensions.width, plotWidth: plot.width))
                }
                .alignmentGuide(.top) { dimensions in
                    dimensions.height + Self.labelGap - plot.minY
                }
        }
    }
}
