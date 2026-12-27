import Accelerate
import Accessibility
import Charts
import RunPlayCore
import SwiftUI

/// Trends workspace: period/range/scope filters, four Swift Charts trend
/// panels, a hover/keyboard inspector, and navigation into a period-filtered
/// All Runs view.
struct TrendsView: View {
    var appState: AppState
    @Bindable var viewModel: TrendsViewModel
    var organization: LibraryOrganizationModel

    /// Period inspected through hover or the keyboard picker.
    @State private var inspectedKey: WorkoutTrendsPeriodKey?

    var body: some View {
        // The window pins this stack; see `fillsWorkspace()` on the detail
        // column in ContentView. Without a definite height from there the
        // ideal height of four chart panels inflates the split view past the
        // window and the centred overflow cuts off the header and filter bar.
        VStack(spacing: 0) {
            header
            Divider()
            filterBar
            Divider()
            ScrollView {
                VStack(spacing: AppDesign.Spacing.large) {
                    statisticsRow
                    if viewModel.showsInProgressPeriod {
                        Text(inProgressNote)
                            .font(AppDesign.Typography.compactLabel)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    chartPanels
                    inspector
                    notes
                }
                .padding(AppDesign.Spacing.xLarge)
            }
            overlayStates
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            appState.navigation.refreshTrends()
        }
        .onChange(of: libraryRevision) { _, _ in
            appState.navigation.refreshTrends()
        }
        .onChange(of: viewModel.period) { _, _ in
            inspectedKey = nil
            appState.navigation.refreshTrends()
        }
        .onChange(of: viewModel.range) { _, _ in
            inspectedKey = nil
            appState.navigation.refreshTrends()
        }
        .onChange(of: viewModel.scope) { _, _ in
            inspectedKey = nil
            appState.navigation.refreshTrends()
        }
        .onDisappear {
            viewModel.cancel()
        }
    }

    /// Invalidates trends work when library membership or a run's date changes.
    /// An elevation change refreshes through `AppState.applyElevationChanges`
    /// or `finishElevationPass`.
    ///
    /// Hashed rather than rendered as strings: this is recomputed on every
    /// body pass, and formatting one UUID string per workout would allocate its
    /// way through the whole library each time the mouse moves over a chart.
    private var libraryRevision: Int {
        var hasher = Hasher()
        for workout in appState.workouts {
            hasher.combine(workout.id)
            hasher.combine(workout.metadata.startDate)
            hasher.combine(workout.metadata.recordedUTCOffsetSeconds)
        }
        return hasher.finalize()
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
                Text("Trends")
                    .font(AppDesign.Typography.heading2)
                Text(headerDescription)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if viewModel.isComputing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Updating trends")
            }
        }
        .padding(AppDesign.Spacing.xLarge)
        .accessibilityElement(children: .combine)
    }

    /// One complete sentence per period, so no translation has to splice in
    /// a lowercased period word.
    private var headerDescription: String {
        let byPeriod: String
        switch viewModel.period {
        case .week: byPeriod = studioLocalized("Whole-library trends by week.")
        case .month: byPeriod = studioLocalized("Whole-library trends by month.")
        case .year: byPeriod = studioLocalized("Whole-library trends by year.")
        }
        return byPeriod + " " + studioLocalized("Totals use active time; pauses never contribute. Missing heart-rate or elevation shows as a gap, not zero.")
    }

    private var inProgressNote: String {
        switch viewModel.period {
        case .week: return studioLocalized("The latest week is still in progress.")
        case .month: return studioLocalized("The latest month is still in progress.")
        case .year: return studioLocalized("The latest year is still in progress.")
        }
    }

    // MARK: - Filters

    private var filterBar: some View {
        HStack(spacing: AppDesign.Spacing.large) {
            Picker("Period", selection: $viewModel.period) {
                ForEach(WorkoutTrendsPeriod.allCases, id: \.self) { period in
                    Text(period.title).tag(period)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Group workouts by week, calendar month, or calendar year. Weeks start on the first day of the week set in System Settings.")

            Picker("Range", selection: $viewModel.range) {
                ForEach(WorkoutTrendsRange.allCases, id: \.self) { range in
                    Text(range.title).tag(range)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Show whole periods covering the selected time range")

            scopePicker
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
        .padding(.vertical, AppDesign.Spacing.medium)
    }

    private var scopePicker: some View {
        Picker("Scope", selection: scopeBinding) {
            Text("All Workouts").tag(WorkoutTrendsScope.entireLibrary)
            Text("Current All Runs Filter").tag(WorkoutTrendsScope.currentLibraryFilter)
            ForEach(organization.smartCollections) { collection in
                Text(collection.name).tag(WorkoutTrendsScope.smartCollection(collection.id))
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 240)
        .help("Limit trends to the whole library, the current All Runs query, or one smart collection")
    }

    /// Picks scope; a smart-collection tag needs the collection to still exist.
    private var scopeBinding: Binding<WorkoutTrendsScope> {
        Binding<WorkoutTrendsScope>(
            get: { viewModel.scope },
            set: { newValue in
                if case .smartCollection(let id) = newValue,
                   !organization.smartCollections.contains(where: { $0.id == id }) {
                    return
                }
                viewModel.scope = newValue
            }
        )
    }

    // MARK: - Statistics

    private var statisticsRow: some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.xxxLarge) {
            stat(
                title: studioLocalized("Distance"),
                value: DisplayFormatter.formatDistanceKm(viewModel.aggregation?.totalDistanceMeters ?? 0)
            )
            stat(title: studioLocalized("Active Time"), value: DisplayFormatter.formatDuration(viewModel.aggregation?.totalActiveSeconds ?? 0))
            stat(title: studioLocalized("Runs"), value: "\(viewModel.aggregation?.includedRunCount ?? 0)")
            stat(
                title: studioLocalized("Mean Pace"),
                value: (viewModel.aggregation?.meanActivePaceSecondsPerKilometer).map { DisplayFormatter.formatPace($0) } ?? "—"
            )
            stat(
                title: studioLocalized("Mean HR"),
                value: heartRateStat,
                caption: heartRateCaption
            )
            stat(
                title: studioLocalized("Ascent"),
                value: DisplayFormatter.formatElevation(viewModel.aggregation?.totalAscentMeters),
                caption: ascentCaption
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(viewModel.accessibilitySummary()?.spokenSummary ?? studioLocalized("Trends"))
    }

    private var heartRateStat: String {
        guard let heartRate = viewModel.aggregation?.meanHeartRateBPM else { return "—" }
        return DisplayFormatter.formatHeartRate(heartRate)
    }

    private var heartRateCaption: String? {
        guard let aggregation = viewModel.aggregation,
              aggregation.meanHeartRateBPM != nil,
              aggregation.heartRateContributingRuns < aggregation.includedRunCount else {
            return nil
        }
        return studioLocalized("from \(aggregation.heartRateContributingRuns) of \(aggregation.includedRunCount) runs")
    }

    private var ascentCaption: String? {
        guard let aggregation = viewModel.aggregation,
              aggregation.totalAscentMeters != nil,
              aggregation.ascentContributingRuns < aggregation.includedRunCount else {
            return nil
        }
        return studioLocalized("from \(aggregation.ascentContributingRuns) of \(aggregation.includedRunCount) runs")
    }

    private func stat(title: String, value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
            Text(title)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppDesign.Typography.metricValue)
                .monospacedDigit()
            if let caption {
                Text(caption)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Charts

    @ViewBuilder
    private var chartPanels: some View {
        if let aggregation = viewModel.aggregation {
            VStack(spacing: AppDesign.Spacing.xLarge) {
                TrendsChartPanel(
                    metric: .distance,
                    points: viewModel.chartPoints(for: .distance),
                    calendar: viewModel.chartCalendar,
                    color: AppDesign.MetricColor.distance,
                    spokenSummary: viewModel.chartAccessibilitySummary(for: .distance).spokenSummary,
                    onHoverPeriod: { inspectedKey = $0 },
                    onNavigate: navigate
                )
                TrendsChartPanel(
                    metric: .pace,
                    points: viewModel.chartPoints(for: .pace),
                    calendar: viewModel.chartCalendar,
                    color: AppDesign.MetricColor.pace,
                    spokenSummary: viewModel.chartAccessibilitySummary(for: .pace).spokenSummary,
                    onHoverPeriod: { inspectedKey = $0 },
                    onNavigate: navigate
                )
                TrendsChartPanel(
                    metric: .heartRate,
                    points: viewModel.chartPoints(for: .heartRate),
                    calendar: viewModel.chartCalendar,
                    color: AppDesign.MetricColor.heartRate,
                    spokenSummary: viewModel.chartAccessibilitySummary(for: .heartRate).spokenSummary,
                    onHoverPeriod: { inspectedKey = $0 },
                    onNavigate: navigate
                )
                TrendsChartPanel(
                    metric: .ascent,
                    points: viewModel.chartPoints(for: .ascent),
                    calendar: viewModel.chartCalendar,
                    color: AppDesign.MetricColor.elevation,
                    spokenSummary: viewModel.chartAccessibilitySummary(for: .ascent).spokenSummary,
                    onHoverPeriod: { inspectedKey = $0 },
                    onNavigate: navigate
                )
            }
            .disabled(aggregation.buckets.isEmpty)
        }
    }

    private func navigate(_ key: WorkoutTrendsPeriodKey) {
        guard let bucket = viewModel.aggregation?.buckets.first(where: { $0.id == key }),
              bucket.runCount > 0 else {
            return
        }
        appState.navigation.showWorkoutsInTrendsPeriod(key)
    }

    // MARK: - Inspector

    /// Hover-driven period detail plus a keyboard/VoiceOver navigation path.
    private var inspector: some View {
        HStack(spacing: AppDesign.Spacing.medium) {
            Picker("Period detail", selection: inspectorBinding) {
                Text("None").tag(WorkoutTrendsPeriodKey?.none)
                ForEach(recentKeys, id: \.self) { key in
                    if let key {
                        Text(viewModel.periodLabel(for: key)).tag(WorkoutTrendsPeriodKey?.some(key))
                    }
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 180)

            if let inspected = inspectedDetail {
                Text(inspected)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let key = resolvedInspectedKey, inspectedRunCount > 0 {
                    Button {
                        navigate(key)
                    } label: {
                        Label("View Runs (\(inspectedRunCount))", systemImage: "list.bullet")
                    }
                    .accessibilityLabel("View the \(inspectedRunCount) runs in \(viewModel.periodLabel(for: key))")
                }
            }
            Spacer()
        }
    }

    /// Bounded most-recent period list (newest first) for the keyboard path.
    ///
    /// A period inspected by hovering an older bar is added even when it falls
    /// outside the bound, so the picker's selection always has a matching tag.
    private var recentKeys: [WorkoutTrendsPeriodKey?] {
        let keys = viewModel.aggregation?.buckets.map(\.id) ?? []
        var recent = Array(keys.suffix(60))
        if let inspected = resolvedInspectedKey, !recent.contains(inspected) {
            recent.insert(inspected, at: 0)
        }
        return recent.reversed().map { Optional($0) }
    }

    /// The inspected period only while the current window still contains it.
    /// A scope or range change can retire a period out from under the hover.
    private var resolvedInspectedKey: WorkoutTrendsPeriodKey? {
        guard let inspectedKey, viewModel.containsPeriod(inspectedKey) else { return nil }
        return inspectedKey
    }

    private var inspectorBinding: Binding<WorkoutTrendsPeriodKey?> {
        Binding<WorkoutTrendsPeriodKey?>(
            get: { resolvedInspectedKey },
            set: { inspectedKey = $0 }
        )
    }

    private var inspectedDetail: String? {
        guard let key = resolvedInspectedKey,
              let bucket = viewModel.aggregation?.buckets.first(where: { $0.id == key }) else {
            return nil
        }
        var parts: [String] = [
            viewModel.periodLabel(for: key),
            studioLocalized("\(bucket.runCount) runs"),
            DisplayFormatter.formatDistanceKm(bucket.totalDistanceMeters)
        ]
        if let pace = bucket.meanActivePaceSecondsPerKilometer {
            parts.append(DisplayFormatter.formatPace(pace))
        }
        if let heartRate = bucket.meanHeartRateBPM {
            let heartRateText = DisplayFormatter.formatHeartRate(heartRate)
            parts.append(bucket.heartRateContributingRuns < bucket.runCount
                ? studioLocalized("\(heartRateText) (from \(bucket.heartRateContributingRuns) of \(bucket.runCount) runs)")
                : heartRateText)
        }
        if let ascent = bucket.totalAscentMeters {
            let ascentText = DisplayFormatter.formatElevation(ascent)
            parts.append(bucket.ascentContributingRuns < bucket.runCount
                ? studioLocalized("\(ascentText) ascent (from \(bucket.ascentContributingRuns) of \(bucket.runCount) runs)")
                : studioLocalized("\(ascentText) ascent"))
        }
        return parts.joined(separator: " · ")
    }

    private var inspectedRunCount: Int {
        guard let key = resolvedInspectedKey else { return 0 }
        return viewModel.aggregation?.buckets.first(where: { $0.id == key })?.runCount ?? 0
    }

    private var notes: some View {
        Text("Runs count entirely in the period they start in, on their recorded local date. “Last N months” always starts on a whole period. Ascent uses corrected elevation when available, otherwise the raw source ascent.")
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Overlay states

    @ViewBuilder
    private var overlayStates: some View {
        switch viewModel.loadState {
        case .idle, .loading, .ready:
            EmptyView()
        case .empty(let reason):
            emptyState(reason)
        case .failed(let message):
            ContentUnavailableView {
                Label("Trends Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
        }
    }

    @ViewBuilder
    private func emptyState(_ reason: TrendsEmptyReason) -> some View {
        switch reason {
        case .noWorkouts:
            ContentUnavailableView {
                Label("No Workouts", systemImage: "chart.bar.xaxis")
            } description: {
                Text("Import workouts to see distance, pace, heart-rate, and ascent trends over time.")
            }
        case .noDatedWorkouts:
            ContentUnavailableView {
                Label("No Dated Workouts", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("None of your workouts carries a start date, so they cannot be placed on a timeline.")
            }
        case .scopeExcludedAll:
            ContentUnavailableView {
                Label("No Runs In Scope", systemImage: "line.diagonal")
            } description: {
                Text("The selected scope matches no workouts. Try All Workouts or another collection.")
            }
        }
    }
}

/// The time axis that every Trends chart shares.
enum TrendsChartAxis {
    /// From the start of the first period to the end of the last one. The end
    /// comes from the buckets, which are Gregorian whatever the system
    /// calendar is.
    static func domain(of points: [TrendsChartPoint]) -> ClosedRange<Date> {
        guard let first = points.map(\.periodStart).min(),
              let last = points.map(\.periodEnd).max(),
              first <= last else {
            return .distantPast ... .distantFuture
        }
        return first...last
    }

    /// The starts of up to six evenly spread periods, whatever their length.
    static func marks(for periodStarts: [Date]) -> [Date] {
        let step = max(1, Int((Double(periodStarts.count) / 6).rounded(.up)))
        return stride(from: 0, to: periodStarts.count, by: step).map { periodStarts[$0] }
    }
}

/// One Trends chart panel: title, chart, gap-aware series, tap navigation,
/// and a chart accessibility descriptor.
private struct TrendsChartPanel: View {
    let metric: TrendsMetric
    let points: [TrendsChartPoint]
    /// The calendar of the buckets, which places each mark in its period.
    let calendar: Calendar
    let color: Color
    let spokenSummary: String
    let onHoverPeriod: (WorkoutTrendsPeriodKey?) -> Void
    let onNavigate: (WorkoutTrendsPeriodKey) -> Void

    /// Contiguous non-nil runs; gaps between them are never bridged.
    private var contiguousSeries: [[TrendsChartPoint]] {
        TrendsChartPoint.gapSplitSeries(points)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(metric.chartTitle) per period")
                    .font(AppDesign.Typography.sectionHeadline)
                Spacer()
            }
            if metric == .pace, let domain = paceDomain {
                chart.chartYScale(domain: domain)
            } else if points.contains(where: { $0.value != nil }) {
                chart
            } else {
                Text(noDataMessage)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(AppDesign.Spacing.large)
        .background(AppDesign.panelBackground)
        .accessibilityElement(children: .contain)
    }

    /// The pace axis starts near the data, not at zero. The margin keeps the
    /// axis when there is one period, or when every period has the same pace.
    private var paceDomain: ClosedRange<Double>? {
        let paces = points.compactMap(\.value)
        guard let fastest = paces.min(), let slowest = paces.max() else { return nil }
        return (fastest - 15)...(slowest + 15)
    }

    /// One complete sentence per metric rather than a unit word spliced into
    /// an English sentence.
    private var noDataMessage: String {
        switch metric {
        case .distance: return studioLocalized("No kilometres data in this scope.")
        case .pace: return studioLocalized("No s/km data in this scope.")
        case .heartRate: return studioLocalized("No beats per minute data in this scope.")
        case .ascent: return studioLocalized("No metres data in this scope.")
        }
    }

    private var chart: some View {
        Chart {
            ForEach(contiguousSeries.indices, id: \.self) { seriesIndex in
                ForEach(contiguousSeries[seriesIndex]) { point in
                    switch metric {
                    case .distance, .ascent:
                        BarMark(
                            x: .value("Period", point.periodStart, unit: unit, calendar: calendar),
                            y: .value(metric.chartTitle, point.value ?? 0)
                        )
                        .foregroundStyle(color)
                        .cornerRadius(2)
                    case .pace, .heartRate:
                        LineMark(
                            x: .value("Period", point.periodStart, unit: unit, calendar: calendar),
                            y: .value(metric.chartTitle, point.value ?? 0),
                            // Without a distinct series, Charts joins every
                            // LineMark in the chart into one line and draws
                            // straight through the gaps, however the points
                            // are grouped in the builder.
                            series: .value("Section", seriesIndex)
                        )
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        PointMark(
                            x: .value("Period", point.periodStart, unit: unit, calendar: calendar),
                            y: .value(metric.chartTitle, point.value ?? 0)
                        )
                        .foregroundStyle(color)
                    }
                }
            }
        }
        // Every panel covers the same periods, also those it has no value for,
        // so one period is at one place in all of them.
        .chartXScale(domain: TrendsChartAxis.domain(of: points))
        .chartXAxis {
            AxisMarks(values: TrendsChartAxis.marks(for: points.map(\.periodStart))) { _ in
                AxisValueLabel(format: axisFormat, centered: false)
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel {
                    if let numeric = value.as(Double.self) {
                        Text(metric.axisLabel(numeric))
                    }
                }
            }
        }
        .frame(minHeight: 160)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            onHoverPeriod(period(at: location, proxy: proxy, geometry: geometry))
                        case .ended:
                            onHoverPeriod(nil)
                        }
                    }
                    .onTapGesture { location in
                        if let key = period(at: location, proxy: proxy, geometry: geometry) {
                            onNavigate(key)
                        }
                    }
            }
        }
        .accessibilityLabel("\(metric.chartTitle) per period")
        .accessibilityValue(spokenSummary)
        .accessibilityChartDescriptor(
            TrendsChartDescriptor(metric: metric, points: points, summary: spokenSummary)
        )
    }

    private func period(
        at location: CGPoint,
        proxy: ChartProxy,
        geometry: GeometryProxy
    ) -> WorkoutTrendsPeriodKey? {
        guard let plotFrame = proxy.plotFrame else { return nil }
        let origin = geometry[plotFrame].origin
        let x = location.x - origin.x
        guard x >= 0, let instant: Date = proxy.value(atX: x) else { return nil }
        var nearest: TrendsChartPoint?
        for point in points where nearest == nil
            || abs(point.periodStart.timeIntervalSince(instant)) < abs(nearest!.periodStart.timeIntervalSince(instant)) {
            nearest = point
        }
        return nearest?.key
    }

    private var unit: Calendar.Component {
        switch periodKind {
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    private var periodKind: WorkoutTrendsPeriod {
        points.first?.key.kind ?? .month
    }

    private var axisFormat: Date.FormatStyle {
        switch periodKind {
        case .week: return .dateTime.month(.abbreviated).day()
        case .month: return .dateTime.month(.abbreviated).year()
        case .year: return .dateTime.year()
        }
    }

}

extension TrendsMetric {
    /// A y-axis tick label. A short period's marks can be less than one apart,
    /// so a number keeps the decimals it needs.
    func axisLabel(_ value: Double, locale: Locale? = nil) -> String {
        switch self {
        case .distance, .heartRate, .ascent:
            return AxisTickLabel.number(value, locale: locale)
        case .pace:
            return DisplayFormatter.formatPaceShort(value)
        }
    }
}

/// Audio-graph descriptor for one Trends chart: period starts on the x axis,
/// gap-split series, spoken summary as the chart summary.
private struct TrendsChartDescriptor: AXChartDescriptorRepresentable {
    let metric: TrendsMetric
    let points: [TrendsChartPoint]
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let populated = points.filter { $0.value != nil }
        let xScale = AXNumericDataAxisDescriptor(
            title: studioLocalized("Period start"),
            range: xRange,
            gridlinePositions: []
        ) { value in
            let date = Date(timeIntervalSince1970: value)
            return date.formatted(.dateTime.month(.abbreviated).year())
        }
        let yValues = populated.compactMap(\.value)
        let (yMin, yMax) = vDSP.bounds(yValues) ?? (0, 1)
        let yScale = AXNumericDataAxisDescriptor(
            title: "\(metric.chartTitle) (\(DisplayFormatter.unitSymbol(forToken: metric.unit)))",
            range: min(yMin, yMax)...max(yMin, yMax, yMin + 0.001),
            gridlinePositions: []
        ) { value in
            switch metric {
            case .pace:
                return DisplayFormatter.formatPace(value)
            case .heartRate:
                return DisplayFormatter.formatHeartRate(value)
            case .distance:
                return DisplayFormatter.formatKilometers(value * 1_000, fractionDigits: 1)
            case .ascent:
                return DisplayFormatter.formatMeters(value)
            }
        }

        let series = TrendsChartPoint.gapSplitSeries(points)
        let dataSeries = series.enumerated().map { index, group in
            AXDataSeriesDescriptor(
                name: series.count == 1
                    ? "\(metric.chartTitle)"
                    : studioLocalized("\(metric.chartTitle), section \(index + 1)"),
                isContinuous: metric == .distance || metric == .ascent,
                dataPoints: group.map {
                    AXDataPoint(
                        x: $0.periodStart.timeIntervalSince1970,
                        y: $0.value ?? 0
                    )
                }
            )
        }
        return AXChartDescriptor(
            title: studioLocalized("\(metric.chartTitle) per period"),
            summary: summary,
            xAxis: xScale,
            yAxis: yScale,
            additionalAxes: [],
            series: dataSeries
        )
    }

    private var xRange: ClosedRange<Double> {
        let starts = points.map { $0.periodStart.timeIntervalSince1970 }
        guard let (first, last) = vDSP.bounds(starts), last > first else {
            return 0...1
        }
        return first...last
    }
}
