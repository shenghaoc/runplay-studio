import Foundation
import SwiftUI
import RunPlayCore

/// Main comparison view: the primary run and the comparison run together.
struct CompareView: View {
    var appState: AppState
    var comparison: ComparisonViewModel

    var body: some View {
        VStack(spacing: 0) {
            comparisonSelector
            Divider()

            if let pair = comparison.comparisonPair {
                GeometryReader { geometry in
                    ScrollView {
                        comparisonContent(primary: pair.primary, comparison: pair.comparison)
                            .padding(AppDesign.Spacing.large)
                            // A tall window's extra height goes to the map.
                            .frame(minHeight: geometry.size.height)
                    }
                }
            } else {
                ComparisonEmptyView(
                    workoutCount: appState.workouts.count,
                    primaryName: appState.selectedWorkout?.displayName,
                    onImport: { appState.showImporter = true }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppDesign.workspaceBackground)
        .navigationTitle("Compare")
    }

    // MARK: - Content

    private func comparisonContent(primary: RunWorkout, comparison other: RunWorkout) -> some View {
        VStack(spacing: AppDesign.Spacing.large) {
            if let summary = comparison.comparisonSummary {
                ComparisonSummaryView(summary: summary)
            }

            alignmentControls

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: AppDesign.Spacing.large) {
                    comparisonMap(primary: primary, comparison: other)
                    splitTables
                }
                VStack(spacing: AppDesign.Spacing.large) {
                    comparisonMap(primary: primary, comparison: other)
                    splitTables
                }
            }
            .layoutPriority(1)

            ComparisonChartView(
                metrics: comparison.comparisonMetrics,
                alignedMetrics: comparison.alignedChartPoints,
                alignmentMode: comparison.alignmentMode,
                isRouteAwareReady: comparison.isRouteAwareReady,
                primaryName: primary.displayName,
                comparisonName: other.displayName
            )
            .padding(AppDesign.Spacing.large)
            .frame(height: 190)
            .panelBackground()
        }
    }

    private func comparisonMap(primary: RunWorkout, comparison other: RunWorkout) -> some View {
        ComparisonMapView(
            primaryWorkout: primary,
            comparisonWorkout: other,
            warnings: comparison.comparisonDisplayWarnings,
            comparison: comparison
        )
        .frame(minWidth: 360, idealWidth: 360, maxWidth: .infinity)
        .layoutPriority(1)
    }

    private var splitTables: some View {
        let routeAware = comparison.alignmentMode == .routeAware
        let laps = comparison.recordedLapComparisons
        let caveats = Array(Set(laps.flatMap(\.caveats))).sorted()
        return VStack(spacing: AppDesign.Spacing.large) {
            ComparisonTableView(
                title: Text(routeAware ? "Distance Splits (not route-aligned)" : "Split Active Pace (min/km)"),
                help: Text(
                    routeAware
                        ? "Kilometre splits remain ordinary cumulative-distance splits. They are not DTW aligned."
                        : "Split comparison uses active time and excludes recording gaps."
                ),
                indexHeader: Text("km"),
                deltaHeader: Text("Δ"),
                rows: comparison.splitComparisons.map(ComparisonTableRow.init)
            )
            if !laps.isEmpty {
                ComparisonTableView(
                    title: Text("Recorded Laps (ordinal)"),
                    help: Text("Pairs lap 1 with lap 1 only. Not route-aligned, even in Route-Aware mode."),
                    caveat: caveats.isEmpty ? nil : caveats.joined(separator: " • "),
                    indexHeader: Text("Lap"),
                    deltaHeader: Text("Δ Active"),
                    rows: laps.map(ComparisonTableRow.init)
                )
            }
        }
        .padding(AppDesign.Spacing.large)
        // Wide enough for the tables' fixed columns in every language.
        .frame(
            minWidth: ComparisonTableView.tableWidth + 2 * AppDesign.Spacing.large,
            maxWidth: 480,
            minHeight: 240,
            maxHeight: .infinity
        )
        .panelBackground()
    }

    // MARK: - Alignment controls

    private var alignmentControls: some View {
        let vm = comparison
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            HStack(spacing: AppDesign.Spacing.large) {
                Text("Alignment")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)

                Picker("Alignment", selection: Binding(
                    get: { vm.alignmentMode },
                    set: { comparison.setComparisonAlignmentMode($0) }
                )) {
                    ForEach(ComparisonAlignmentMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)
                .help(vm.alignmentMode.helpText)
                .accessibilityLabel("Comparison alignment mode")
                .accessibilityValue(vm.alignmentMode.displayName)
                .accessibilityHint(vm.alignmentMode.helpText)

                Spacer(minLength: 0)
            }

            // On its own line: beside the picker it was cut in a small window.
            Text(vm.alignmentMode.helpText)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if vm.alignmentMode == .routeAware {
                routeAwareStatusPanel
            }
        }
        .padding(AppDesign.Spacing.large)
        .panelBackground()
    }

    @ViewBuilder
    private var routeAwareStatusPanel: some View {
        let vm = comparison
        switch vm.routeAlignmentLoadState {
        case .idle:
            EmptyView()
        case .loading:
            HStack(spacing: AppDesign.Spacing.small) {
                ProgressView()
                    .controlSize(.small)
                Text("Aligning routes…")
                    .font(AppDesign.Typography.compactMetric)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Aligning routes")
        case .ready:
            if let snapshot = vm.routeAlignmentSnapshot,
               case .available(let quality) = snapshot.availability {
                let status = snapshot.diagnostics.compactStatusLabel
                let matchedPart = snapshot.diagnostics.matchedPartLabel
                HStack(spacing: AppDesign.Spacing.medium) {
                    Label {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                            Text("\(quality.displayName) · \(status)")
                                .lineLimit(2)
                            if let matchedPart {
                                Text(matchedPart)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } icon: {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    .font(AppDesign.Typography.compactMetric)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Route alignment \(quality.displayName). \(status)")
                .accessibilityValue(matchedPart ?? "")
            }
        case .unavailable(let reason):
            HStack(alignment: .top, spacing: AppDesign.Spacing.medium) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppDesign.comparisonOrange)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                    Text(reason.userFacingExplanation)
                        .font(AppDesign.Typography.compactMetric)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    useDistanceAlignmentFallbackButton
                }
                Spacer(minLength: 0)
            }
        case .failed(let message):
            HStack(alignment: .top, spacing: AppDesign.Spacing.medium) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(AppDesign.comparisonOrange)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                    Text(message)
                        .font(AppDesign.Typography.compactMetric)
                        .foregroundStyle(.secondary)
                    useDistanceAlignmentFallbackButton
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Shared recovery CTA for Route-Aware alignment unavailable/failed states.
    /// Kept in one place so both banners stay accessibility-parity.
    private var useDistanceAlignmentFallbackButton: some View {
        Button("Use Distance Alignment") {
            comparison.setComparisonAlignmentMode(.distance)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Switch to distance-based comparison when route-aware alignment cannot be used")
        .accessibilityLabel("Use Distance Alignment")
    }

    // MARK: - Selector

    private var comparisonSelector: some View {
        ViewThatFits(in: .horizontal) {
            wideComparisonSelector
            compactComparisonSelector
        }
    }

    private var wideComparisonSelector: some View {
        HStack(spacing: AppDesign.Spacing.xxLarge) {
            primaryRunLabel

            Spacer(minLength: AppDesign.Spacing.large)

            Image(systemName: "arrow.left.arrow.right")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppDesign.comparisonOrange)

            comparisonPickerSection

            Spacer()

            comparisonActions
        }
        .padding(.horizontal, AppDesign.Spacing.xxLarge)
        .padding(.vertical, AppDesign.Spacing.large)
        .background(AppDesign.panelBackground)
    }

    private var compactComparisonSelector: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            HStack {
                primaryRunLabel
                Spacer()
                comparisonActions
            }

            HStack {
                Image(systemName: "arrow.down")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppDesign.comparisonOrange)
                Text("vs.")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
            }

            comparisonPickerSection
        }
        .padding(.horizontal, AppDesign.Spacing.xxLarge)
        .padding(.vertical, AppDesign.Spacing.large)
        .background(AppDesign.panelBackground)
    }

    private var comparisonActions: some View {
        clearButton
    }

    private var primaryRunLabel: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            Text("Primary Run")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
            Text(appState.selectedWorkout?.displayName ?? studioLocalized("None"))
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
                .help("The run that the comparison run is measured against")
            if let date = appState.selectedWorkout.flatMap(WorkoutLibraryEntry.canonicalStartDate(for:)) {
                Text(RunDateText.dateAndTime(date))
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var comparisonPickerSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            Text("Compare With")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)

            if comparison.availableForComparison.isEmpty {
                if appState.workouts.count < 2 {
                    Button(action: { appState.showImporter = true }) {
                        Label("Import another run", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Import another run to compare")
                    .accessibilityLabel("Import another run")
                } else {
                    Text("No other workouts")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                comparisonMenu
            }

            if let message = comparison.comparisonSelectionMessage {
                Text(message)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(AppDesign.comparisonOrange)
            }
        }
    }

    /// A menu, not a picker: the open run keeps its place in the list but
    /// cannot be chosen.
    private var comparisonMenu: some View {
        let runs = comparison.comparisonMenuRuns
        let selectedID = comparison.openingWorkoutID ?? comparison.comparisonWorkout?.id
        let selected = (runs.favorites + runs.others).first { $0.id == selectedID }
        let title = selected.map { RunDateText.menuTitle(for: $0) } ?? studioLocalized("Select workout")
        return Menu {
            Toggle("Select workout", isOn: choice(nil, selectedID: selectedID))
            Divider()
            menuItems(runs.favorites, selectedID: selectedID)
            if !runs.favorites.isEmpty {
                Divider()
            }
            menuItems(runs.others, selectedID: selectedID)
        } label: {
            Text(title)
                .lineLimit(1)
        }
        .frame(minWidth: 160, idealWidth: 380, maxWidth: 420, alignment: .leading)
        .help("Choose another run to compare")
        .accessibilityLabel("Compare With")
        .accessibilityValue(title)
    }

    private func menuItems(_ runs: [WorkoutSummary], selectedID: UUID?) -> some View {
        ForEach(runs) { run in
            let isOpen = run.id == appState.selectedWorkout?.id
            Toggle(RunDateText.menuTitle(for: run, isOpen: isOpen), isOn: choice(run.id, selectedID: selectedID))
                .disabled(isOpen)
        }
    }

    /// On for the chosen run. Choosing an item opens its run, also when the
    /// item is already on.
    private func choice(_ id: UUID?, selectedID: UUID?) -> Binding<Bool> {
        Binding(get: { id == selectedID }, set: { _ in comparison.openComparison(id: id) })
    }

    private var clearButton: some View {
        Group {
            if appState.workspaceMode == .comparison {
                Button("Clear") {
                    comparison.clearComparison()
                }
                .font(AppDesign.Typography.compactMetric)
                .controlSize(.regular)
                .help("Exit comparison mode and return to single-workout view")
                .accessibilityLabel("Clear Comparison")
            }
        }
    }
}

// MARK: - Comparison Summary

struct ComparisonSummaryView: View {
    let summary: WorkoutComparisonSummary

    var body: some View {
        // A narrow window puts the cards under the result, to keep their columns.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppDesign.Spacing.large) {
                result
                deltaCards
                    .frame(idealWidth: 420)
                alignedDistance
            }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
                result
                deltaCards
                alignedDistance
            }
        }
        .padding(AppDesign.Spacing.large)
        .panelBackground()
    }

    private var result: some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: winnerIcon)
                .foregroundStyle(winnerColor)
            Text(summary.winner.label)
                .font(.headline)
        }
        .frame(minWidth: 150, alignment: .leading)
    }

    private var deltaCards: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 136), spacing: AppDesign.Spacing.small)],
            spacing: AppDesign.Spacing.small
        ) {
            DeltaCard(label: studioLocalized("Distance"), value: summary.distanceDeltaFormatted)
            DeltaCard(label: studioLocalized("Active Time"), value: summary.activeTimeDeltaFormatted)
                .help("Active time excludes recording gaps.")
            DeltaCard(label: studioLocalized("Elapsed Time"), value: summary.elapsedTimeDeltaFormatted)
                .help("Elapsed time includes pauses and recording gaps.")
            DeltaCard(
                label: String(
                    localized: "compare.delta.paused_time",
                    defaultValue: "Paused",
                    bundle: .main,
                    comment: "Difference in total paused time between the two runs"
                ),
                value: summary.pausedTimeDeltaFormatted
            )
                .help("Paused time is elapsed time minus active time.")
            DeltaCard(label: studioLocalized("Moving (est.)"), value: summary.movingTimeDeltaFormatted)
                .help("Moving time is estimated from route movement. Uncertain active time counts as moving.")
            DeltaCard(label: studioLocalized("Stopped (est.)"), value: summary.stoppedTimeDeltaFormatted)
                .help("Stopped time is estimated from stationary active recording time.")
            DeltaCard(label: studioLocalized("Active Pace"), value: summary.paceDeltaFormatted)
                .help("Pace is calculated from active time.")
            DeltaCard(label: studioLocalized("Moving Pace (est.)"), value: summary.movingPaceDeltaFormatted)
                .help("Moving pace is estimated from moving time and does not replace active pace.")
            DeltaCard(
                label: String(
                    localized: "compare.delta.elevation_gain",
                    defaultValue: "Elevation",
                    bundle: .main,
                    comment: "Difference in elevation gain (total climb) between the two runs"
                ),
                value: summary.elevationGainDeltaFormatted
            )
            if let avgHR = summary.avgHRDeltaFormatted {
                DeltaCard(label: studioLocalized("Avg HR"), value: avgHR)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var alignedDistance: some View {
        if summary.warnings.contains(where: {
            $0 == .differentDistances
                || $0 == .differentRouteShape
                || $0 == .insufficientOverlap
                || $0 == .differentPauseDurations
        }) {
            HStack(spacing: AppDesign.Spacing.small) {
                Image(systemName: "info.circle")
                Text("Aligned over \(commonDistanceLabel)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Names the faster run with its number and its color. Neither result is
    /// an error, so neither is green or red.
    private var winnerIcon: String {
        switch summary.winner {
        case .primary: return "1.circle.fill"
        case .comparison: return "2.circle.fill"
        case .tie: return "equal.circle.fill"
        case .unavailable: return "questionmark.circle"
        }
    }

    private var winnerColor: Color {
        switch summary.winner {
        case .primary: return AppDesign.primaryBlue
        case .comparison: return AppDesign.comparisonOrange
        case .tie: return .secondary
        case .unavailable: return .secondary
        }
    }

    private var commonDistanceLabel: String {
        let common = min(summary.primaryDistanceMeters, summary.comparisonDistanceMeters)
        return DisplayFormatter.formatKilometers(common, fractionDigits: 1)
    }
}

struct DeltaCard: View {
    let label: String
    let value: String

    var body: some View {
        VStack(spacing: AppDesign.Spacing.xxSmall) {
            Text(label)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppDesign.Typography.metricValue.monospacedDigit())
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(.horizontal, AppDesign.Spacing.medium)
        .padding(.vertical, AppDesign.Spacing.small)
        // As tall as the other cards of its row.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppDesign.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.medium))
    }
}

// MARK: - Comparison Empty State

struct ComparisonEmptyView: View {
    let workoutCount: Int
    let primaryName: String?
    let onImport: @MainActor () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "arrow.left.arrow.right")
        } description: {
            Text(message)
            if workoutCount >= 2, primaryName != nil {
                Text("Use the \"Compare With\" picker above to select a second run.")
            }
        } actions: {
            if workoutCount < 2 {
                Button("Import File", systemImage: "doc.badge.plus", action: onImport)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .help("Select a file to import and compare")
                    .accessibilityLabel("Import run")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        if workoutCount < 2 { return studioLocalized("Import another run to compare") }
        if primaryName == nil { return studioLocalized("Select a primary run") }
        return studioLocalized("Select a comparison run")
    }

    private var message: String {
        if workoutCount == 0 { return studioLocalized("No runs loaded yet. Import a GPX, TCX, FIT, or JSON file to get started.") }
        if workoutCount == 1 { return studioLocalized("Only one run is loaded. Import another to compare side-by-side.") }
        if let primaryName { return studioLocalized("Primary: \(primaryName)") }
        return studioLocalized("Choose a run in the sidebar to begin")
    }
}
