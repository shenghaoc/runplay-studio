import SwiftUI
import RunPlayCore
import Charts

struct MetricChartDataPoint: Identifiable, Equatable {
    let id: Int
    let distanceKm: Double
    let value: Double
    let seriesID: Int
    /// Drawn dashed: elevation from a run's fallback source (see
    /// `ElevationChartSourceSplit`).
    var dashed = false
}

/// How an elevation chart separates its two altitude sources. A switch
/// between DEM and recorded altitude always starts a new series, so the line
/// breaks there rather than drawing the offset between sources as a slope;
/// and where a run shows both, its fallback source is dashed.
struct ElevationChartSourceSplit: Equatable {
    /// Per route point, from `ElevationProfileSample.sourceAltitudeIsDEM`.
    let sourceIsDEM: [Bool]
    /// The fallback source: DEM filling gaps in barometric altitude, or
    /// recorded altitude where no tile covered a DEM-corrected run.
    let fallbackIsDEM: Bool

    init(profile: ElevationProfile, recordedAltitudeSensor: RecordedAltitudeSensor) {
        sourceIsDEM = profile.samples.map(\.sourceAltitudeIsDEM)
        fallbackIsDEM = recordedAltitudeSensor == .barometric
    }

    init(sourceIsDEM: [Bool], fallbackIsDEM: Bool) {
        self.sourceIsDEM = sourceIsDEM
        self.fallbackIsDEM = fallbackIsDEM
    }

    /// The legend line for a chart that shows both sources.
    var legend: String {
        fallbackIsDEM
            ? studioLocalized("Dashed sections are DEM elevation filling gaps in the barometric altitude.")
            : studioLocalized("Dashed sections use recorded altitude where no DEM tile covers the route.")
    }
}

enum MetricChartDataBuilder {
    static func elevationValues(
        routePoints: [RoutePoint],
        profile: ElevationProfile
    ) -> [Double?] {
        routePoints.indices.map { index in
            correctedElevation(
                at: index,
                routePoints: routePoints,
                profile: profile
            )
        }
    }

    static func correctedElevation(
        at index: Int,
        routePoints: [RoutePoint],
        profile: ElevationProfile
    ) -> Double? {
        guard routePoints.indices.contains(index),
              profile.samples.indices.contains(index)
        else {
            return nil
        }
        let point = routePoints[index]
        let sample = profile.samples[index]
        guard sample.routePointID == point.id,
              sample.distanceFromStartMeters == point.distanceFromStartMeters,
              sample.routeSegmentIndex == point.routeSegmentIndex
        else {
            return nil
        }
        return sample.correctedAltitudeMeters
    }

    static func build(
        routePoints: [RoutePoint],
        values: [Double?],
        sourceSplit: ElevationChartSourceSplit? = nil
    ) -> [MetricChartDataPoint] {
        func hasValue(_ index: Int) -> Bool {
            values.indices.contains(index) && values[index].map(\.isFinite) == true
        }
        func isDEM(_ index: Int) -> Bool {
            guard let flags = sourceSplit?.sourceIsDEM, flags.indices.contains(index) else { return false }
            return flags[index]
        }
        let charted = routePoints.indices.filter(hasValue)
        let showsBothSources = sourceSplit != nil
            && charted.contains(where: isDEM)
            && charted.contains(where: { !isDEM($0) })

        var seriesID = 0
        var previousSegment: Int?
        var previousHadValue = false
        var previousWasDEM = false
        return routePoints.indices.compactMap { index in
            let point = routePoints[index]
            guard hasValue(index), let value = values[index] else {
                previousHadValue = false
                return nil
            }
            let pointIsDEM = isDEM(index)
            if !previousHadValue
                || point.routeSegmentIndex != previousSegment
                || pointIsDEM != previousWasDEM {
                seriesID += 1
            }
            previousHadValue = true
            previousSegment = point.routeSegmentIndex
            previousWasDEM = pointIsDEM
            return MetricChartDataPoint(
                id: index,
                distanceKm: point.distanceFromStartMeters / 1_000,
                value: value,
                seriesID: seriesID,
                dashed: showsBothSources && pointIsDEM == sourceSplit?.fallbackIsDEM
            )
        }
    }

    /// The recording segment of each charted point, for counting recording
    /// gaps. A new series is not always a gap: a missing value and a switch of
    /// elevation source start one too.
    static func recordingSegments(
        of points: [MetricChartDataPoint],
        in routePoints: [RoutePoint]
    ) -> [Int] {
        points.map { routePoints[$0.id].routeSegmentIndex }
    }
}


/// The text of the Jump to distance field, in kilometres.
struct SeekDistanceText: Equatable {
    var text = ""
    private var shownText = ""

    /// Whether the user changed the text. Leaving the field unedited must not
    /// seek: its distance is where replay was when the field took focus.
    var isEdited: Bool { text != shownText }

    mutating func show(meters: Double) {
        shownText = String(format: "%.2f", meters / 1_000)
        text = shownText
    }

    /// The typed distance, or nil when it is not a distance on the run.
    ///
    /// The field and the total beside it show two decimals, so a run of
    /// 4,026 m reads "4.03 km". A distance up to the total as shown is on the
    /// run, and it seeks no further than the run's end.
    func meters(upTo totalMeters: Double) -> Double? {
        let shownTotalKm = (totalMeters / 10).rounded() / 100
        guard let km = Double(text.replacingOccurrences(of: ",", with: ".")),
              km >= 0, km <= shownTotalKm else { return nil }
        return min(km * 1_000, totalMeters)
    }
}

/// Displays running metrics as interactive charts using Swift Charts.
///
/// Shows elevation, active pace, heart rate, power, and speed over distance
/// with optional current position indicator and click/drag to seek.
struct MetricsChartView: View {
    let routePoints: [RoutePoint]
    let elevationProfile: ElevationProfile
    let smoothedSpeed: SmoothedSpeedSeries
    /// The run's summary, whose averages the chart speaks.
    let summary: RunSummary
    /// Replay's metrics at its position: the current value of every metric. The
    /// chart must not look a value up by distance, because points share one
    /// while the runner stands still.
    var currentMetrics = SelectedMetrics()
    var smoothingWindow: Int = 5
    var onSeek: ((Double) -> Void)? = nil
    /// Cumulative-distance window emphasized as a translucent band
    /// (personal-record navigation); `nil` draws no band.
    var highlightedRangeMeters: ClosedRange<Double>? = nil
    /// Where the elevation comes from; shown under the Elevation chart.
    var elevationSource: ElevationSourceSummary? = nil
    /// How this workout's heart rate is charted. The default,
    /// `.routePoints`, charts the readings on the route points.
    var heartRate: HeartRateChartPlan = .routePoints

    @State private var selectedMetric: MetricType = .elevation
    @State private var isDragging: Bool = false
    @State private var dragDistance: Double? = nil
    /// Each counts one kind of `ChartScrubFeedback`; a change plays it.
    @State private var kilometreCrossings = 0
    @State private var endSnaps = 0
    @State private var chartData: [MetricChartDataPoint] = []
    @State private var chartAccessibilityBaseModel: ChartAccessibilityModel?
    @State private var downsampledChartSamples: [MetricChartAccessibilitySample] = []
    @State private var seekDistance = SeekDistanceText()
    @FocusState private var seekFieldFocused: Bool

    init(
        routePoints: [RoutePoint],
        elevationProfile: ElevationProfile? = nil,
        smoothedSpeed: SmoothedSpeedSeries,
        summary: RunSummary,
        currentMetrics: SelectedMetrics = SelectedMetrics(),
        smoothingWindow: Int = 5,
        onSeek: ((Double) -> Void)? = nil,
        highlightedRangeMeters: ClosedRange<Double>? = nil,
        elevationSource: ElevationSourceSummary? = nil,
        heartRate: HeartRateChartPlan = .routePoints
    ) {
        self.routePoints = routePoints
        self.elevationProfile = elevationProfile ?? ElevationProfile(routePoints: routePoints)
        self.smoothedSpeed = smoothedSpeed
        self.summary = summary
        self.currentMetrics = currentMetrics
        self.smoothingWindow = smoothingWindow
        self.onSeek = onSeek
        self.highlightedRangeMeters = highlightedRangeMeters
        self.elevationSource = elevationSource
        self.heartRate = heartRate
        self._selectedMetric = State(initialValue: Self.initialMetric(for: heartRate))
    }

    /// The metric the picker opens on. A run with no route has nothing to show
    /// for elevation, pace, power or speed, so it opens on the one chart that
    /// has data.
    static func initialMetric(for plan: HeartRateChartPlan) -> MetricType {
        plan.opensOnHeartRate ? .heartRate : .elevation
    }

    enum MetricType: String, CaseIterable {
        case elevation = "Elevation"
        case pace = "Active Pace"
        case heartRate = "Heart Rate"
        case power = "Power"
        case speed = "Speed"

        /// Localized name for display; the raw value is an identifier.
        var displayName: String {
            switch self {
            case .elevation: return studioLocalized("Elevation")
            case .pace: return studioLocalized("Active Pace")
            case .heartRate: return studioLocalized("Heart Rate")
            case .power: return studioLocalized("Power")
            case .speed: return studioLocalized("Speed")
            }
        }

        var chartColor: Color {
            switch self {
            case .elevation: return AppDesign.MetricColor.elevation
            case .pace: return AppDesign.MetricColor.pace
            case .heartRate: return AppDesign.MetricColor.heartRate
            case .power: return AppDesign.MetricColor.power
            case .speed: return AppDesign.MetricColor.speed
            }
        }

        /// A y-axis tick label, with the decimals the tick needs: marks at 20
        /// and 20.5 must not both read "20".
        func axisLabel(_ value: Double, locale: Locale? = nil) -> String {
            switch self {
            // Metres through the measurement formatter: "50 m", "50米" (zh-Hans), "50公尺" (zh-Hant).
            case .elevation:
                return DisplayFormatter.formatMeters(
                    value, fractionDigits: AxisTickLabel.decimals(for: value), locale: locale
                )
            case .pace:
                let mins = Int(value) / 60
                let secs = Int(value) % 60
                return "\(mins):\(String(format: "%02d", secs))"
            case .heartRate, .power: return AxisTickLabel.number(value, locale: locale)
            // Speed keeps one decimal, as in the readout.
            case .speed: return AxisTickLabel.number(value, minimumDecimals: 1, locale: locale)
            }
        }

        var unit: String {
            switch self {
            case .elevation: return "m"
            case .pace: return "s/km"
            case .heartRate: return "bpm"
            case .power: return "W"
            case .speed: return "m/s"
            }
        }

        /// The run's average, as the header and the panels show it, or nil when
        /// the summary has none.
        func average(in summary: RunSummary) -> Double? {
            func positive(_ value: Double) -> Double? { value > 0 ? value : nil }
            switch self {
            case .elevation: return nil
            case .pace: return positive(summary.averagePaceSecondsPerKilometer)
            case .heartRate: return AverageHeartRateDisplay.value(for: summary)
            case .power: return summary.averagePowerWatts
            case .speed: return positive(summary.averageSpeedMetersPerSecond)
            }
        }
    }

    private var currentDistance: Double { currentMetrics.distanceMeters ?? 0 }

    func currentValue(of metric: MetricType) -> Double? {
        switch metric {
        case .elevation: return currentMetrics.altitudeMeters
        case .pace: return currentMetrics.paceSecondsPerKilometer
        case .heartRate: return currentMetrics.heartRateBPM
        case .power: return currentMetrics.powerWatts
        case .speed: return currentMetrics.speedMetersPerSecond
        }
    }

    /// The current value as the replay dock writes it.
    func currentValueText(of metric: MetricType) -> String {
        let hasValue = currentValue(of: metric).map(\.isFinite) == true
        switch metric {
        case .elevation:
            return hasValue ? currentMetrics.formattedElevation : studioLocalized("No elevation data")
        case .pace:
            return hasValue ? currentMetrics.formattedPace : studioLocalized("No pace data")
        case .heartRate:
            return hasValue ? currentMetrics.formattedHeartRate : studioLocalized("No HR data")
        case .power:
            return hasValue ? currentMetrics.formattedPower : studioLocalized("No power data")
        case .speed:
            return hasValue ? currentMetrics.formattedSpeed : studioLocalized("No speed data")
        }
    }

    /// The metric picker and, while a position is shown, the current value.
    private var metricPickerRow: some View {
        HStack {
            Picker("Metric", selection: $selectedMetric) {
                ForEach(MetricType.allCases, id: \.self) { metric in
                    Text(metric.displayName).tag(metric)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            .accessibilityLabel("Chart metric")
            .accessibilityHint(metricPickerHint)
            .help(metricPickerHint)

            Spacer()

            if currentDistance > 0, !chartData.isEmpty {
                HStack(spacing: AppDesign.Spacing.xxSmall) {
                    Circle()
                        .fill(selectedMetric.chartColor)
                        .frame(width: 6, height: 6)
                    Text(currentValueText(of: selectedMetric))
                        .font(AppDesign.Typography.compactMetric.monospacedDigit())
                        .foregroundStyle(selectedMetric.chartColor)
                }
            }
        }
        .padding(.horizontal)
    }

    var body: some View {
        let accessibilityModel = chartAccessibilityModel
        return VStack(spacing: AppDesign.Spacing.medium) {
            metricPickerRow

            if let timeModel = timeDomainModel {
                TimeDomainHeartRateChart(model: timeModel)
            } else {
                ZStack {
                    MetricSeriesChart(
                        points: chartData,
                        metric: selectedMetric,
                        usesStepInterpolation: usesStepInterpolation,
                        xDomain: MetricChartXDomain.kilometers(
                            totalDistanceMeters: routePoints.last?.distanceFromStartMeters ?? 0
                        ),
                        highlightedRangeMeters: highlightedRangeMeters
                    )
                    .equatable()
                    .chartOverlay { proxy in chartInteractionLayer(proxy) }
                    .accessibilityChartDescriptor(MetricChartDescriptor(
                        model: accessibilityModel,
                        samples: downsampledChartSamples,
                        metric: selectedMetric,
                        elevationSourceLabel: selectedMetric == .elevation ? elevationSource?.label : nil
                    ))
                    .accessibilityLabel(accessibilityModel.title)
                    .accessibilityValue(accessibilityModel.spokenSummary)
                    .accessibilityAction(named: "Seek earlier") {
                        seekRelative(meters: -100)
                    }
                    .accessibilityAction(named: "Seek later") {
                        seekRelative(meters: 100)
                    }
                    .frame(height: 180)
                    .padding(.horizontal)

                    if chartData.isEmpty {
                        noDataOverlay
                    }
                }

                // Always-visible summary for VoiceOver and sighted keyboard users.
                if !chartData.isEmpty {
                    Text(accessibilityModel.spokenSummary)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .accessibilityLabel("Chart summary")
                        .accessibilityValue(accessibilityModel.spokenSummary)
                }

                elevationSourceNote

                // Keyboard-accessible seek alternative
                if !chartData.isEmpty {
                    DisclosureGroup("Jump to distance") {
                        seekDistanceContent
                            .padding(.top, AppDesign.Spacing.xSmall)
                    }
                    .font(AppDesign.Typography.compactMetric)
                    .padding(.horizontal)
                    .accessibilityHint("Keyboard alternative to dragging the chart")
                }
            }
        }
        .onAppear {
            refreshChartData()
            seekDistance.show(meters: currentDistance)
        }
        .onChange(of: selectedMetric) { _, _ in refreshChartData() }
        .onChange(of: routePoints) { _, _ in refreshChartData() }
        .onChange(of: smoothingWindow) { _, _ in refreshChartData() }
        .onChange(of: summary) { _, _ in refreshChartData() }
        .onChange(of: heartRate) { previous, current in
            if HeartRateChartPlan.movesPickerToHeartRate(from: previous, to: current) {
                selectedMetric = .heartRate
            }
            refreshChartData()
        }
        .onChange(of: currentDistance) { _, newValue in
            if !seekFieldFocused {
                seekDistance.show(meters: newValue)
            }
        }
        .onChange(of: seekFieldFocused) { _, isFocused in
            guard !isFocused else { return }
            if seekDistance.isEdited {
                commitSeekDistance()
            } else {
                // Replay may have moved on while the field had focus.
                seekDistance.show(meters: currentDistance)
            }
        }
    }

    // MARK: - Position And Drag

    /// The position cursor and the drag-to-seek surface over the chart.
    @ViewBuilder
    private func chartInteractionLayer(_ proxy: ChartProxy) -> some View {
        let displayDistance = isDragging ? (dragDistance ?? currentDistance) : currentDistance
        GeometryReader { geometry in
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleChartDrag(at: value.location, proxy: proxy, geometry: geometry)
                        }
                        .onEnded { _ in
                            handleChartDragEnd()
                        }
                )
                .sensoryFeedback(.levelChange, trigger: kilometreCrossings)
                .sensoryFeedback(.alignment, trigger: endSnaps)
        }
        MetricChartCursor(
            proxy: proxy,
            distanceMeters: displayDistance,
            isDragging: isDragging,
            label: currentValueText(of: selectedMetric)
        )
    }

    // MARK: - Seek Distance Control

    private var seekDistanceContent: some View {
        let totalKm = (routePoints.last?.distanceFromStartMeters ?? 0) / 1000
        return HStack(spacing: AppDesign.Spacing.small) {
            Text("Jump to")
                .font(AppDesign.Typography.compactMetric)
                .foregroundStyle(.tertiary)

            TextField("km", text: $seekDistance.text)
                .font(AppDesign.Typography.monoCaption)
                .frame(width: 80)
                .textFieldStyle(.roundedBorder)
                .focused($seekFieldFocused)
                .accessibilityLabel("Jump to distance in kilometers")
                .onSubmit { commitSeekDistance() }

            Stepper(value: Binding(
                get: { currentDistance / 1000 },
                set: { newKm in
                    let distance = max(0, min(newKm * 1000, totalKm * 1000))
                    onSeek?(distance)
                    seekDistance.show(meters: distance)
                }
            ), in: 0...max(totalKm, 0.01), step: 0.1) {
                Text(verbatim: "\(DisplayFormatter.formatDecimal(currentDistance / 1000, fractionDigits: 2)) / \(DisplayFormatter.formatDistanceKm(totalKm * 1_000))")
                    .font(AppDesign.Typography.monoCaption)
            }
            .accessibilityLabel("Adjust jump distance")
            .accessibilityValue(DisplayFormatter.formatDistanceKm(currentDistance))
        }
        .padding(.horizontal)
    }

    private func commitSeekDistance() {
        let total = routePoints.last?.distanceFromStartMeters ?? 0
        guard let meters = seekDistance.meters(upTo: total) else {
            seekDistance.show(meters: currentDistance)
            return
        }
        onSeek?(meters)
        seekDistance.show(meters: meters)
    }

    private func seekRelative(meters: Double) {
        let total = routePoints.last?.distanceFromStartMeters ?? 0
        let next = max(0, min(currentDistance + meters, total))
        onSeek?(next)
        seekDistance.show(meters: next)
    }

    private var chartAccessibilityModel: ChartAccessibilityModel {
        let base = chartAccessibilityBaseModel ?? ChartAccessibilityModel.make(
            metricName: selectedMetric.displayName,
            unit: selectedMetric.unit,
            values: [],
            seriesIDs: [],
            currentValue: nil,
            totalDistanceMeters: routePoints.last?.distanceFromStartMeters ?? 0
        )
        return base.updatingCurrentValue(currentValue(of: selectedMetric))
    }

    // MARK: - No Data Overlay

    private var noDataIcon: String {
        switch selectedMetric {
        case .heartRate: return "heart.slash"
        case .power: return "bolt.slash"
        default: return "chart.line.downtrend.xyaxis"
        }
    }

    private var noDataOverlay: some View {
        VStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: noDataIcon)
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(noDataMessage)
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Chart Interaction

    private func handleChartDrag(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let anchor = proxy.plotFrame else { return }
        let plotFrame = geometry[anchor]
        guard plotFrame.width > 0 else { return }
        // A drag past an edge of the plot stops at the start or the finish.
        let plotX = min(max(location.x - plotFrame.origin.x, 0), plotFrame.width)
        guard let positionKm: Double = proxy.value(atX: plotX, as: Double.self) else { return }

        let totalDistance = routePoints.last?.distanceFromStartMeters ?? 0
        guard let distance = ChartSelectionMapper.distanceForChartPosition(
            positionKm: positionKm,
            totalDistanceMeters: totalDistance
        ) else { return }

        switch ChartScrubFeedback.event(from: dragDistance, to: distance, totalDistanceMeters: totalDistance) {
        case .kilometre: kilometreCrossings += 1
        case .snap: endSnaps += 1
        case nil: break
        }
        isDragging = true
        dragDistance = distance

        onSeek?(distance)
    }

    private func handleChartDragEnd() {
        isDragging = false
        dragDistance = nil
    }

    // MARK: - Chart Data

    private func refreshChartData() {
        let smoothedValues: [Double?]

        switch selectedMetric {
        case .elevation:
            smoothedValues = MetricChartDataBuilder.elevationValues(
                routePoints: routePoints,
                profile: elevationProfile
            )
        case .pace:
            smoothedValues = smoothedSpeed.paces
        case .heartRate:
            // A standalone series is charted as the held readings the accessor
            // resolves for each route point, unsmoothed. Heart rate recorded on
            // the route points is smoothed, as power is.
            smoothedValues = heartRate.heldValuesByRoutePoint
                ?? MetricSmoother.smoothHeartRate(from: routePoints, windowSize: smoothingWindow)
        case .power:
            smoothedValues = MetricSmoother.smoothPower(from: routePoints, windowSize: smoothingWindow)
        case .speed:
            smoothedValues = smoothedSpeed.speeds
        }

        let updatedData = MetricChartDataBuilder.build(
            routePoints: routePoints,
            values: smoothedValues,
            sourceSplit: selectedMetric == .elevation ? elevationSourceSplit : nil
        )
        chartData = updatedData
        chartAccessibilityBaseModel = accessibilityBaseModel(
            for: selectedMetric,
            values: updatedData.map(\.value),
            seriesIDs: MetricChartDataBuilder.recordingSegments(of: updatedData, in: routePoints)
        )
        downsampledChartSamples = MetricChartAccessibilityBuilder.downsample(updatedData)
    }

    /// What the chart of `metric` says about the values it draws, without the
    /// current value.
    ///
    /// Power's chart line is smoothed but the Power & Running Dynamics panel
    /// shows raw Max Power, so the descriptor summary reports the raw series'
    /// range — otherwise a VoiceOver user hears a smoothed maximum that
    /// contradicts the panel a sighted user reads on the same screen. A held
    /// standalone series reports its own readings too: the line repeats each
    /// one across many route points.
    ///
    /// The averages are the summary's, for the same reason.
    func accessibilityBaseModel(
        for metric: MetricType, values: [Double], seriesIDs: [Int]
    ) -> ChartAccessibilityModel {
        let aggregatesFromValues: [Double]?
        switch metric {
        case .power:
            aggregatesFromValues = routePoints.compactMap { point in
                guard let watts = point.powerWatts,
                      MetricValidation.isValidPower(watts) else { return nil }
                return watts
            }
        case .heartRate:
            aggregatesFromValues = heartRate.reportedReadings
        case .elevation, .pace, .speed:
            aggregatesFromValues = nil
        }
        return ChartAccessibilityModel.make(
            metricName: metric.displayName,
            unit: metric.unit,
            values: values,
            seriesIDs: seriesIDs,
            currentValue: nil,
            totalDistanceMeters: routePoints.last?.distanceFromStartMeters ?? 0,
            aggregatesFromValues: aggregatesFromValues,
            average: metric.average(in: summary)
        )
    }

    private var elevationSourceSplit: ElevationChartSourceSplit {
        ElevationChartSourceSplit(
            profile: elevationProfile,
            recordedAltitudeSensor: elevationSource?.recordedAltitudeSensor ?? .unknown
        )
    }

    /// The source label, the dashed-line legend when both sources show, and
    /// the correction notes, read as one element by VoiceOver.
    @ViewBuilder
    private var elevationSourceNote: some View {
        if selectedMetric == .elevation, let source = elevationSource {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                Text("Source: \(source.label)")
                    .font(AppDesign.Typography.compactLabel.weight(.semibold))
                if chartData.contains(where: \.dashed) {
                    Text(elevationSourceSplit.legend)
                }
                ForEach(source.notes, id: \.self) { note in
                    Text(note)
                }
            }
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.secondary)
            // Wrap, never truncate: the notes carry the plain warning that DEM
            // replaced altitude from an unstated sensor.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .accessibilityElement(children: .combine)
        }
    }

    private var metricPickerHint: String {
        HeartRateChartPlan.metricPickerHint(
            paceSelected: selectedMetric == .pace,
            chartsOverTime: timeDomainModel != nil
        )
    }

    /// The over-time heart-rate chart, when that is what this run shows: Heart
    /// Rate selected on a run whose readings have no route to be charted along.
    private var timeDomainModel: TimeDomainHeartRateChartModel? {
        guard selectedMetric == .heartRate, let points = heartRate.timeDomainPoints else { return nil }
        return TimeDomainHeartRateChartModel.make(
            points: points, average: AverageHeartRateDisplay.value(for: summary)
        )
    }

    /// A standalone series on a routed run holds each reading until the next,
    /// so it is drawn as the steps the source reported. A curve through
    /// readings would show values nothing measured, and the smoothing the
    /// route-point metrics get would average readings into numbers the source
    /// never produced.
    private var usesStepInterpolation: Bool {
        selectedMetric == .heartRate && heartRate.heldValuesByRoutePoint != nil
    }

    private var noDataMessage: String {
        switch selectedMetric {
        case .heartRate: return studioLocalized("No heart rate data available")
        case .power: return studioLocalized("No power data available")
        default: return studioLocalized("No chart data available")
        }
    }
}
