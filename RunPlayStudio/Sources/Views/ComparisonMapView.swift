import RunPlayCore
import SwiftUI

/// Displays both comparison routes on one Apple Maps surface with a native 2D/3D toggle.
struct ComparisonMapView: View {
    let primaryWorkout: RunWorkout
    let comparisonWorkout: RunWorkout
    let warnings: [ComparisonWarning]
    @Bindable var comparison: ComparisonViewModel

    @State private var displayMode: RouteMapDisplayMode = .twoD
    @State private var fitRequest = 0
    @State private var presentationRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    private var commonDistance: Double {
        comparison.comparisonCommonDistanceMeters
    }

    private var isRouteAware: Bool {
        comparison.isRouteAwareReady
    }

    private var alignedMetrics: ComparisonAlignedMetrics {
        comparison.comparisonAlignedMetrics
    }

    private var comparisonSummary: ComparisonAccessibilitySummary {
        if isRouteAware {
            let snapshot = comparison.routeAlignmentSnapshot
            let metrics = alignedMetrics
            return ComparisonAccessibilitySummary(
                primaryName: primaryWorkout.displayName,
                comparisonName: comparisonWorkout.displayName,
                commonDistanceMeters: commonDistance,
                selectedDistanceMeters: comparison.clampedComparisonDistanceMeters,
                primaryTimeLabel: metrics.primaryElapsedFormatted,
                comparisonTimeLabel: metrics.comparisonElapsedFormatted,
                deltaLabel: metrics.elapsedDeltaFormatted,
                warnings: warnings.map(\.message) + (snapshot?.diagnostics.warnings ?? []),
                alignmentModeName: ComparisonAlignmentMode.routeAware.displayName,
                routeAlignmentQualityName: snapshot?.availability.quality?.displayName,
                matchedDistanceMeters: snapshot?.totalAlignedDistanceMeters,
                primaryCoverageFraction: snapshot?.diagnostics.primaryCoverageFraction,
                comparisonCoverageFraction: snapshot?.diagnostics.comparisonCoverageFraction,
                alignedProgressMeters: comparison.clampedAlignedProgressMeters,
                mappedPrimaryDistanceMeters: metrics.primaryDistanceMeters,
                mappedComparisonDistanceMeters: metrics.comparisonDistanceMeters,
                spatialSeparationMeters: metrics.spatialSeparationMeters
            )
        }
        let metrics = comparison.comparisonDistanceMetrics
        return ComparisonAccessibilitySummary(
            primaryName: primaryWorkout.displayName,
            comparisonName: comparisonWorkout.displayName,
            commonDistanceMeters: commonDistance,
            selectedDistanceMeters: comparison.clampedComparisonDistanceMeters,
            primaryTimeLabel: metrics.primaryElapsedFormatted,
            comparisonTimeLabel: metrics.comparisonElapsedFormatted,
            deltaLabel: metrics.elapsedTimeDeltaFormatted,
            warnings: warnings.map(\.message),
            alignmentModeName: ComparisonAlignmentMode.distance.displayName
        )
    }

    private var routes: [RouteMapLine] {
        RouteMapContent.segmentedRoutes(
            idPrefix: "primary",
            points: primaryWorkout.routePoints,
            style: .primary
        ) + RouteMapContent.segmentedRoutes(
            idPrefix: "comparison",
            points: comparisonWorkout.routePoints,
            style: .comparison
        )
    }

    private var markers: [RouteMapMarker] {
        var markers = RouteMapContent.endpointMarkers(
            points: primaryWorkout.routePoints,
            idPrefix: "primary",
            startTitle: studioLocalized("Primary Start"),
            finishTitle: studioLocalized("Primary Finish")
        )
        markers += RouteMapContent.endpointMarkers(
            points: comparisonWorkout.routePoints,
            idPrefix: "comparison",
            startTitle: studioLocalized("Comparison Start"),
            finishTitle: studioLocalized("Comparison Finish")
        )

        if isRouteAware {
            let metrics = alignedMetrics
            if metrics.primaryDistanceMeters > 0 || metrics.comparisonDistanceMeters > 0 {
                if let marker = RouteMapContent.marker(
                    points: primaryWorkout.routePoints,
                    distance: metrics.primaryDistanceMeters,
                    id: "primary-current",
                    title: studioLocalized("Primary run at matched position"),
                    style: .primaryCurrent
                ) {
                    markers.append(marker)
                }
                if let marker = RouteMapContent.marker(
                    points: comparisonWorkout.routePoints,
                    distance: metrics.comparisonDistanceMeters,
                    id: "comparison-current",
                    title: studioLocalized("Comparison run at matched position"),
                    style: .comparisonCurrent
                ) {
                    markers.append(marker)
                }
            }
        } else {
            let distance = comparison.clampedComparisonDistanceMeters
            if distance > 0 {
                if let marker = RouteMapContent.marker(
                    points: primaryWorkout.routePoints,
                    distance: distance,
                    id: "primary-current",
                    title: studioLocalized("Primary at selected distance"),
                    style: .primaryCurrent
                ) {
                    markers.append(marker)
                }
                if let marker = RouteMapContent.marker(
                    points: comparisonWorkout.routePoints,
                    distance: distance,
                    id: "comparison-current",
                    title: studioLocalized("Comparison at selected distance"),
                    style: .comparisonCurrent
                ) {
                    markers.append(marker)
                }
            }
        }
        return markers
    }

    var body: some View {
        VStack(spacing: AppDesign.Spacing.medium) {
            map
            if !warnings.isEmpty {
                comparisonWarnings
            }
            if isRouteAware {
                matchedRouteSliderBar
            } else {
                distanceSliderBar
            }
        }
        .focusedSceneValue(\.mapActions, MapActions(
            isAvailable: { true },
            fit: { fitRequest += 1 },
            togglePresentation: {
                displayMode = displayMode == .threeD ? .twoD : .threeD
                presentationRequest += 1
            },
            canTogglePresentation: { true }
        ))
        .onAppear {
            comparison.clampComparisonDistance()
        }
    }

    private var map: some View {
        RouteMapCanvas(
            displayMode: $displayMode,
            routes: routes,
            markers: markers,
            fitRequest: fitRequest,
            presentationRequest: presentationRequest,
            controlBottomInset: 0,
            animateCamera: !reduceMotion
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Comparison route map")
        .accessibilityValue(comparisonSummary.spokenSummary)
        // An overlay, not a sibling of the map: the legend's width must never
        // become the map's.
        .overlay(alignment: .topLeading) {
            comparisonLegend
                .padding()
        }
        .frame(minHeight: 280)
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.large))
    }

    /// Compact while both names fit in the map. A longer name gets the map's
    /// width and is cut with an ellipsis; its row still speaks the whole name.
    private var comparisonLegend: some View {
        ViewThatFits(in: .horizontal) {
            // The divider would stretch the legend over the whole map.
            legendContent
                .fixedSize(horizontal: true, vertical: false)
            legendContent
        }
    }

    private var legendContent: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            // The symbol repeats the map marker's glyph for this route.
            legendRow(
                color: AppDesign.primaryBlue,
                symbol: RouteMapMarkerStyle.primaryCurrent.glyph,
                label: studioLocalized("Primary: \(primaryWorkout.displayName)")
            )
            legendRow(
                color: AppDesign.comparisonOrange,
                symbol: RouteMapMarkerStyle.comparisonCurrent.glyph,
                label: studioLocalized("Comparison: \(comparisonWorkout.displayName)")
            )

            Divider()

            HStack(spacing: AppDesign.Spacing.small) {
                Circle().fill(AppDesign.energeticGreen).frame(width: 6, height: 6)
                Text("Start")
                    .font(AppDesign.Typography.compactLabel)
            }
            HStack(spacing: AppDesign.Spacing.small) {
                Circle().fill(AppDesign.alertRed).frame(width: 6, height: 6)
                Text("Finish")
                    .font(AppDesign.Typography.compactLabel)
            }
        }
        .font(AppDesign.Typography.compactMetric)
        .padding(AppDesign.Spacing.medium)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.medium))
        .accessibilityElement(children: .combine)
    }

    private func legendRow(color: Color, symbol: String, label: String) -> some View {
        HStack(spacing: AppDesign.Spacing.small) {
            if differentiateWithoutColor {
                Text(symbol)
                    .font(AppDesign.Typography.compactLabel.weight(.bold))
                    .foregroundStyle(color)
                    .frame(width: 16, alignment: .center)
                    .accessibilityHidden(true)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color)
                    .frame(width: 16, height: 3)
                    .accessibilityHidden(true)
            }
            Text(label)
                .font(AppDesign.Typography.compactLabel)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private var comparisonWarnings: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            ForEach(warnings, id: \.self) { warning in
                Label(warning.message, systemImage: warning.icon)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(AppDesign.comparisonOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(AppDesign.Spacing.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground()
    }

    private var distanceSliderBar: some View {
        let metrics = comparison.comparisonDistanceMetrics
        let end = DisplayFormatter.formatDistanceKm(commonDistance)
        return sliderBar(
            title: Text("Distance Along Route"),
            position: $comparison.selectedComparisonDistanceMeters,
            spokenPosition: comparison.clampedComparisonDistanceMeters,
            total: commonDistance,
            text: SliderBarText(
                startHelp: Text("Jump to start (0 km)"),
                startLabel: Text("Jump to start"),
                sliderLabel: Text("Distance along route"),
                endHelp: Text("Jump to end (\(end))"),
                endLabel: Text("Jump to end"),
                endValue: end
            ),
            readout: {
                Text(metrics.selectedDistanceFormatted)
                    .font(AppDesign.Typography.compactMetric.monospacedDigit())
                if commonDistance > 0 {
                    Text(verbatim: "/ \(end)")
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.tertiary)
                }
            },
            detail: { EmptyView() },
            metrics: metricsGrid(
                [
                    (studioLocalized("Elapsed"), metrics.primaryElapsedFormatted, metrics.comparisonElapsedFormatted,
                     metrics.elapsedTimeDeltaFormatted, metrics.elapsedTimeDeltaSeconds),
                    (studioLocalized("Active"), metrics.primaryActiveFormatted, metrics.comparisonActiveFormatted,
                     metrics.activeTimeDeltaFormatted, metrics.activeTimeDeltaSeconds),
                    (studioLocalized("Moving (est.)"), metrics.primaryMovingFormatted, metrics.comparisonMovingFormatted,
                     metrics.movingTimeDeltaFormatted, metrics.movingTimeDeltaSeconds),
                    (studioLocalized("Stopped (est.)"), metrics.primaryStoppedFormatted, metrics.comparisonStoppedFormatted,
                     metrics.stoppedTimeDeltaFormatted, metrics.stoppedTimeDeltaSeconds),
                    (studioLocalized("Active Pace"), metrics.primaryPaceFormatted, metrics.comparisonPaceFormatted,
                     metrics.paceDeltaFormatted, metrics.paceDeltaSecondsPerKm),
                ],
                help: Text("Elapsed includes pauses. Active excludes recording gaps. Moving and stopped time are estimates.")
            )
        )
    }

    private var matchedRouteSliderBar: some View {
        let total = comparison.totalAlignedDistanceMeters
        let progress = comparison.clampedAlignedProgressMeters
        let metrics = alignedMetrics
        let primaryDistance = DisplayFormatter.formatDistanceKm(metrics.primaryDistanceMeters)
        let comparisonDistance = DisplayFormatter.formatDistanceKm(metrics.comparisonDistanceMeters)
        return sliderBar(
            title: Text("Matched Route Progress"),
            position: Binding(
                get: { comparison.clampedAlignedProgressMeters },
                set: { comparison.setAlignedProgressFromUser($0) }
            ),
            spokenPosition: progress,
            total: total,
            text: SliderBarText(
                startHelp: Text("Jump to start of matched route"),
                startLabel: Text("Jump to start of matched route"),
                sliderLabel: Text("Matched route progress"),
                endHelp: Text("Jump to end of matched route"),
                endLabel: Text("Jump to end of matched route"),
                endValue: nil
            ),
            readout: {
                Text(verbatim: "\(DisplayFormatter.formatDecimal(progress / 1000, fractionDigits: 2)) / \(DisplayFormatter.formatDistanceKm(total))")
                    .font(AppDesign.Typography.compactMetric.monospacedDigit())
            },
            detail: {
                Group {
                    Text("Primary run \(primaryDistance) ↔ Comparison run \(comparisonDistance)")
                    Text("Matched positions are \(metrics.spatialSeparationFormatted)")
                }
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            },
            metrics: metricsGrid(
                [
                    (studioLocalized("Elapsed"), metrics.primaryElapsedFormatted, metrics.comparisonElapsedFormatted,
                     metrics.elapsedDeltaFormatted, metrics.elapsedDeltaSeconds),
                    (studioLocalized("Active"), metrics.primaryActiveFormatted, metrics.comparisonActiveFormatted,
                     metrics.activeDeltaFormatted, metrics.activeDeltaSeconds),
                    (studioLocalized("Moving (est.)"), metrics.primaryMovingFormatted, metrics.comparisonMovingFormatted,
                     metrics.movingDeltaFormatted, metrics.movingDeltaSeconds),
                    (studioLocalized("Stopped (est.)"), metrics.primaryStoppedFormatted, metrics.comparisonStoppedFormatted,
                     metrics.stoppedDeltaFormatted, metrics.stoppedDeltaSeconds),
                    (studioLocalized("Active Pace"), metrics.primaryPaceFormatted, metrics.comparisonPaceFormatted,
                     metrics.paceDeltaFormatted, metrics.activePaceDeltaSecondsPerKm),
                ],
                help: Text("Matched-section clocks begin at the current alignment block start. Unmatched prefixes are excluded.")
            )
        )
    }

    /// The words that differ between the distance bar and the matched-route bar.
    private struct SliderBarText {
        let startHelp: Text
        let startLabel: Text
        let sliderLabel: Text
        let endHelp: Text
        let endLabel: Text
        /// Spoken with the end button; the matched-route bar has none.
        let endValue: String?
    }

    /// The bar under the map: a title and readout, a slider from 0 to `total`
    /// between its two jump buttons, and the metrics at the slider's position.
    private func sliderBar(
        title: Text,
        position: Binding<Double>,
        spokenPosition: Double,
        total: Double,
        text: SliderBarText,
        @ViewBuilder readout: () -> some View,
        @ViewBuilder detail: () -> some View,
        metrics: some View
    ) -> some View {
        VStack(spacing: AppDesign.Spacing.small) {
            HStack {
                title
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.tertiary)
                Spacer()
                readout()
            }

            detail()

            HStack(spacing: AppDesign.Spacing.small) {
                Button {
                    position.wrappedValue = 0
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .buttonStyle(.borderless)
                .controlSize(.large)
                .help(text.startHelp)
                .accessibilityLabel(text.startLabel)
                .disabled(total <= 0)

                Slider(value: position, in: 0...max(total, 1), step: max(total / 500, 1))
                    .tint(AppDesign.comparisonOrange)
                    .accessibilityLabel(text.sliderLabel)
                    .accessibilityValue(DisplayFormatter.formatDistanceKm(spokenPosition))
                    .disabled(total <= 0)

                let endButton = Button {
                    position.wrappedValue = total
                } label: {
                    Image(systemName: "forward.end.fill")
                }
                .buttonStyle(.borderless)
                .controlSize(.large)
                .help(text.endHelp)
                .accessibilityLabel(text.endLabel)
                .disabled(total <= 0)
                if let endValue = text.endValue {
                    endButton.accessibilityValue(endValue)
                } else {
                    endButton
                }
            }

            metrics
        }
        .padding(AppDesign.Spacing.medium)
        .panelBackground()
    }

    /// One row of the metrics grid; `deltaValue` picks the delta's colour.
    private typealias MetricRow = (
        label: String, primary: String, comparison: String, delta: String, deltaValue: Double?
    )

    private func metricsGrid(_ rows: [MetricRow], help: Text) -> some View {
        Grid(horizontalSpacing: AppDesign.Spacing.large, verticalSpacing: AppDesign.Spacing.xSmall) {
            GridRow {
                Text("")
                Text(studioLocalized("Primary"))
                Text("Comparison")
                Text("Delta")
            }
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.tertiary)

            ForEach(rows, id: \.label) { row in
                GridRow {
                    metricLabel(row.label)
                    metricValue(row.primary, color: AppDesign.primaryBlue)
                    metricValue(row.comparison, color: AppDesign.comparisonOrange)
                    metricValue(row.delta, color: AppDesign.deltaColor(row.deltaValue))
                }
            }
        }
        .help(help)
    }

    private func metricLabel(_ label: String) -> some View {
        Text(label)
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricValue(_ value: String, color: Color) -> some View {
        Text(value)
            .font(AppDesign.Typography.compactMetric.monospacedDigit())
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
