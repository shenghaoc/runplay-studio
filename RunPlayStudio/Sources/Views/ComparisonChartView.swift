import SwiftUI
import RunPlayCore
import Charts


/// Chart showing active-pace comparison over distance or matched route progress.
///
/// Route-Aware series are split per alignment block so gaps are not bridged.
struct ComparisonChartView: View {
    let metrics: [ComparisonMetricPoint]
    let alignedMetrics: [AlignedComparisonMetricPoint]
    let alignmentMode: ComparisonAlignmentMode
    let isRouteAwareReady: Bool
    let primaryName: String
    let comparisonName: String

    init(
        metrics: [ComparisonMetricPoint],
        alignedMetrics: [AlignedComparisonMetricPoint] = [],
        alignmentMode: ComparisonAlignmentMode = .distance,
        isRouteAwareReady: Bool = false,
        primaryName: String,
        comparisonName: String
    ) {
        self.metrics = metrics
        self.alignedMetrics = alignedMetrics
        self.alignmentMode = alignmentMode
        self.isRouteAwareReady = isRouteAwareReady
        self.primaryName = primaryName
        self.comparisonName = comparisonName
    }

    private var usesAlignedChart: Bool {
        alignmentMode == .routeAware && isRouteAwareReady && !alignedMetrics.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            HStack(alignment: .lastTextBaseline) {
                Text(usesAlignedChart ? "Active Pace Over Matched Route" : "Active Pace Over Distance")
                    .font(AppDesign.Typography.sectionHeadline)
                Text("(lower is faster)")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
            }
            .help(
                usesAlignedChart
                    ? "Pace uses active time along matched route progress. Alignment blocks are not connected across gaps."
                    : "Pace uses active time and excludes recording gaps."
            )

            if usesAlignedChart {
                alignedChart
            } else if metrics.isEmpty {
                ComparisonChartEmptyView()
            } else {
                distanceChart
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(chartAccessibilityModel.spokenSummary)
    }

    private var distanceChart: some View {
        Chart {
            ForEach(metrics) { point in
                if let primaryPace = point.primaryPace, primaryPace.isFinite {
                    LineMark(
                        x: .value("Distance (km)", point.distanceKm),
                        y: .value("min/km", primaryPace),
                        series: .value("Series", "P")
                    )
                    .foregroundStyle(AppDesign.primaryBlue)
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }

                if let comparisonPace = point.comparisonPace, comparisonPace.isFinite {
                    LineMark(
                        x: .value("Distance (km)", point.distanceKm),
                        y: .value("min/km", comparisonPace),
                        series: .value("Series", "C")
                    )
                    .foregroundStyle(AppDesign.comparisonOrange)
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
        }
        .chartXAxis { distanceAxis }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis { paceAxis }
        .chartLegend(position: .bottom) { legend }
    }

    private var alignedChart: some View {
        Chart {
            ForEach(alignedMetrics) { point in
                if let primaryPace = point.primaryPace, primaryPace.isFinite {
                    LineMark(
                        x: .value("Matched route (km)", point.alignedProgressKm),
                        y: .value("min/km", primaryPace),
                        series: .value("Series", "P-\(point.blockIndex)")
                    )
                    .foregroundStyle(AppDesign.primaryBlue)
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
                if let comparisonPace = point.comparisonPace, comparisonPace.isFinite {
                    LineMark(
                        x: .value("Matched route (km)", point.alignedProgressKm),
                        y: .value("min/km", comparisonPace),
                        series: .value("Series", "C-\(point.blockIndex)")
                    )
                    .foregroundStyle(AppDesign.comparisonOrange)
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { value in
                AxisValueLabel {
                    if let km = value.as(Double.self) {
                        Text(DisplayFormatter.formatKilometers(km * 1_000, fractionDigits: 1))
                    }
                }
                AxisGridLine()
                    .foregroundStyle(.quaternary)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis { paceAxis }
        .chartLegend(position: .bottom) { legend }
    }

    private var distanceAxis: some AxisContent {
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

    private var paceAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 5)) { value in
            AxisValueLabel {
                if let pace = value.as(Double.self) {
                    Text(DisplayFormatter.formatPaceShort(pace))
                }
            }
            AxisGridLine()
                .foregroundStyle(.quaternary)
        }
    }

    private var legend: some View {
        HStack(spacing: AppDesign.Spacing.xLarge) {
            Label(truncatedName(primaryName), systemImage: "circle.fill")
                .foregroundStyle(AppDesign.primaryBlue)
                .font(AppDesign.Typography.compactMetric)
            Label(truncatedName(comparisonName), systemImage: "circle.fill")
                .foregroundStyle(AppDesign.comparisonOrange)
                .font(AppDesign.Typography.compactMetric)
        }
    }

    /// Its average is the plain mean of the available pace samples.
    var chartAccessibilityModel: ChartAccessibilityModel {
        if usesAlignedChart {
            // One loop, without the intermediate arrays of compactMap and +.
            var paces: [Double] = []
            paces.reserveCapacity(alignedMetrics.count * 2)
            var seriesIDs: [Int] = []
            seriesIDs.reserveCapacity(alignedMetrics.count)
            for metric in alignedMetrics {
                if let p = metric.primaryPace { paces.append(p) }
                if let c = metric.comparisonPace { paces.append(c) }
                seriesIDs.append(metric.blockIndex)
            }
            return ChartAccessibilityModel.make(
                metricName: studioLocalized("Active Pace Over Matched Route"),
                unit: "s/km",
                values: paces,
                seriesIDs: seriesIDs,
                currentValue: nil,
                totalDistanceMeters: alignedMetrics.last?.alignedProgressMeters ?? 0
            ).updatingTitles(
                title: studioLocalized("Active Pace Over Matched Route"),
                xAxisTitle: studioLocalized("Matched route"),
                xAxisUnit: "km"
            )
        }
        // One loop, without the intermediate arrays of compactMap and +.
        var paces: [Double] = []
        paces.reserveCapacity(metrics.count * 2)
        for metric in metrics {
            if let p = metric.primaryPace { paces.append(p) }
            if let c = metric.comparisonPace { paces.append(c) }
        }
        return ChartAccessibilityModel.make(
            metricName: studioLocalized("Active Pace"),
            unit: "s/km",
            values: paces,
            seriesIDs: [0],
            currentValue: nil,
            totalDistanceMeters: (metrics.last?.distanceMeters ?? 0)
        )
    }

    private func truncatedName(_ name: String) -> String {
        if name.count > 20 {
            return String(name.prefix(18)) + "…"
        }
        return name
    }
}

private extension ChartAccessibilityModel {
    func updatingTitles(title: String, xAxisTitle: String, xAxisUnit: String) -> ChartAccessibilityModel {
        ChartAccessibilityModel(
            title: title,
            xAxisTitle: xAxisTitle,
            xAxisUnit: xAxisUnit,
            yAxisTitle: yAxisTitle,
            yAxisUnit: yAxisUnit,
            series: series,
            totalDistanceMeters: totalDistanceMeters,
            gapCount: gapCount
        )
    }
}

// MARK: - Chart Empty State

struct ComparisonChartEmptyView: View {
    var body: some View {
        VStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text("No pace data to chart")
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
            Text("Both runs need GPS route points with timing data to build a pace comparison.")
                .font(AppDesign.Typography.compactMetric)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
    }
}

// MARK: - Comparison Table

extension Text {
    /// A column header with the run's colour as a dot, so that the numbers
    /// below it need none.
    static func runHeader(_ title: String, color: Color) -> Text {
        let dot = Text(Image(systemName: "circle.fill")).font(.system(size: 7)).foregroundStyle(color)
        return Text("\(dot) \(title)" as LocalizedStringKey).accessibilityLabel(Text(title))
    }
}

/// One row of a comparison table: a kilometre split or a recorded lap.
struct ComparisonTableRow: Identifiable {
    let id: UUID
    let index: Int
    let primary: String?
    let comparison: String?
    let delta: String
    let deltaSecondsPerKm: Double?
    /// Drawn as an icon beside the delta and spoken with it. Recorded laps show none.
    let winner: RunPlayCore.ComparisonResult?

    init(_ split: SplitComparison) {
        id = split.id
        index = split.splitIndex
        primary = split.primarySplit?.formattedPace
        comparison = split.comparisonSplit?.formattedPace
        delta = split.formattedPaceDelta
        deltaSecondsPerKm = split.paceDeltaSecondsPerKm
        winner = split.winner
    }

    init(_ lap: RecordedLapComparison) {
        id = lap.id
        index = lap.lapIndex
        primary = lap.primaryLap?.formattedActivePace
        comparison = lap.comparisonLap?.formattedActivePace
        delta = lap.formattedActivePaceDelta
        deltaSecondsPerKm = lap.activePaceDeltaSecondsPerKm
        winner = nil
    }
}

/// The table of kilometre splits or of recorded laps in the comparison
/// workspace. Neither is route-aligned: splits are cumulative-distance splits,
/// and laps pair by ordinal.
struct ComparisonTableView: View {
    let title: Text
    let help: Text
    var caveat: String?
    let indexHeader: Text
    let deltaHeader: Text
    let rows: [ComparisonTableRow]

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            title
                .font(AppDesign.Typography.sectionHeadline)
                .foregroundStyle(.secondary)
                .help(help)

            if let caveat {
                Text(caveat)
                    .font(AppDesign.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if rows.isEmpty {
                // Only the split table is shown without rows.
                Text("No splits to compare")
                    .font(AppDesign.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                Table(rows) {
                    TableColumn(indexHeader) { row in
                        Text("\(row.index)")
                            .monospacedDigit()
                    }
                    .width(min: Self.indexWidth, ideal: Self.indexWidth)

                    TableColumn(Text.runHeader(studioLocalized("Primary"), color: AppDesign.primaryBlue)) { row in
                        paceCell(row.primary)
                    }
                    .width(min: Self.selectedWidth, ideal: Self.selectedWidth)

                    TableColumn(Text.runHeader(studioLocalized("Comparison"), color: AppDesign.comparisonOrange)) { row in
                        paceCell(row.comparison)
                    }
                    .width(min: Self.comparisonWidth, ideal: Self.comparisonWidth)

                    TableColumn(deltaHeader) { row in
                        deltaCell(row)
                    }
                    .width(min: Self.deltaWidth, ideal: Self.deltaWidth)
                }
                // Without a minimum, the table below the map kept its header
                // and lost its rows.
                .frame(minHeight: 120)
            }
        }
    }

    @ViewBuilder
    private func paceCell(_ pace: String?) -> some View {
        if let pace {
            Text(pace)
                .monospacedDigit()
        } else {
            Text("—")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func deltaCell(_ row: ComparisonTableRow) -> some View {
        if let winner = row.winner {
            HStack(spacing: AppDesign.Spacing.xxSmall) {
                Image(systemName: winnerIcon(for: winner))
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(AppDesign.deltaColor(row.deltaSecondsPerKm))
                    .accessibilityHidden(true)
                Text(row.delta)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Active pace difference \(row.delta); \(winner.label)")
        } else {
            Text(row.delta)
                .monospacedDigit()
        }
    }

    // Fixed widths that fit the headers and the widest values in English,
    // Simplified Chinese and Traditional Chinese: a three-digit index,
    // "59:59 /公里", and "+59:59 /km slower" beside the winner icon.
    static let indexWidth: CGFloat = 36
    static let selectedWidth: CGFloat = 80
    static let comparisonWidth: CGFloat = 94
    static let deltaWidth: CGFloat = 140

    /// Width the inset-style table needs (17 pt between columns, 16 pt at
    /// each edge).
    static let tableWidth = indexWidth + selectedWidth + comparisonWidth + deltaWidth + 17 * 3 + 32

    private func winnerIcon(for result: RunPlayCore.ComparisonResult) -> String {
        switch result {
        case .primary: return "1.circle.fill"
        case .comparison: return "2.circle.fill"
        case .tie: return "equal.circle.fill"
        case .unavailable: return "questionmark.circle"
        }
    }
}
