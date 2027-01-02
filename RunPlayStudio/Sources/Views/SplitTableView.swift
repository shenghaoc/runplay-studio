import SwiftUI
import RunPlayCore

/// Workspace for calculated distance splits and source-recorded laps.
///
/// Keeps one Splits tab with an internal mode selector when recorded laps exist.
/// Calculated splits and recorded laps remain distinct concepts.
struct SplitTableView: View {
    let splits: [RunSplit]
    let recordedLaps: [RecordedLap]
    /// Whether the workout has a GPS route. Calculated splits are walked along
    /// it, so without one there are none and the tab says so.
    var hasRoute: Bool = true
    var gradeAdjustedPaces = GradeAdjustedPaces()
    var currentSplitIndex: Int? = nil
    var currentRecordedLapIndex: Int? = nil
    var onSeekToRecordedLap: ((RecordedLap) -> Void)? = nil

    @State private var mode: IntervalMode = .distanceSplits

    enum IntervalMode: String, CaseIterable, Identifiable {
        case distanceSplits = "Distance Splits"
        case recordedLaps = "Recorded Laps"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .distanceSplits: return studioLocalized("Distance Splits")
            case .recordedLaps: return studioLocalized("Recorded Laps")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            header

            if showsModeSelector {
                Picker("Interval type", selection: $mode) {
                    ForEach(IntervalMode.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.tabs)
                .labelsHidden()
                .accessibilityLabel("Interval type")
                .help("Distance Splits are calculated by RunPlay Studio. Recorded Laps come from the source file.")
            } else if let notice = SplitsPresentation.noRecordedLapsNotice(
                hasRoute: hasRoute,
                hasRecordedLaps: !recordedLaps.isEmpty
            ) {
                Text(notice)
                    .font(AppDesign.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No recorded laps available")
            }

            switch effectiveMode {
            case .distanceSplits:
                if let pace = gradeAdjustedPaces.wholeRun {
                    GradeAdjustedPaceSummary(paceSecondsPerKilometer: pace)
                }
                switch SplitsPresentation.distanceSplitsContent(hasRoute: hasRoute) {
                case .table:
                    DistanceSplitsTableView(
                        splits: splits,
                        gradeAdjustedPaces: gradeAdjustedPaces.bySplit,
                        currentSplitIndex: currentSplitIndex,
                        showsPower: splits.contains { $0.averagePowerWatts != nil }
                    )
                case .needsRoute:
                    Label(SplitsPresentation.needsRouteMessage, systemImage: "location.slash")
                        .font(AppDesign.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(SplitsPresentation.needsRouteMessage)
                }
            case .recordedLaps:
                RecordedLapsTableView(
                    recordedLaps: recordedLaps,
                    currentRecordedLapIndex: currentRecordedLapIndex,
                    onSeekToRecordedLap: onSeekToRecordedLap
                )
            }
        }
        // A table fills the width, but a message alone is only as wide as its
        // text and would be centred by the tab's frame, away from its header.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsModeSelector: Bool {
        !recordedLaps.isEmpty
    }

    private var effectiveMode: IntervalMode {
        if recordedLaps.isEmpty { return .distanceSplits }
        return mode
    }

    private var header: some View {
        Text(effectiveMode == .recordedLaps ? "Recorded Laps" : "Splits")
            .font(AppDesign.Typography.sectionHeadline)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Distance splits

/// The whole run's grade-adjusted pace, with what it means.
private struct GradeAdjustedPaceSummary: View {
    let paceSecondsPerKilometer: Double

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            HStack(spacing: AppDesign.Spacing.medium) {
                Text("Grade-adjusted pace (estimate)")
                Text(DisplayFormatter.formatPace(paceSecondsPerKilometer))
                    .monospacedDigit()
            }
            .font(AppDesign.Typography.metricValue)
            Text("The flat-ground pace that would take about the same effort in a race, from the corrected elevation.")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DistanceSplitsTableView: View {
    let splits: [RunSplit]
    let gradeAdjustedPaces: [RunSplit.ID: Double]
    var currentSplitIndex: Int? = nil
    var showsPower: Bool = false

    /// Single source of truth for which columns this table renders, so the
    /// decision is unit-testable rather than buried in the view body.
    private var columns: [SplitTableColumn] {
        SplitTableColumn.visibleColumns(
            showsPower: showsPower, showsGradeAdjustedPace: !gradeAdjustedPaces.isEmpty
        )
    }

    /// Which columns the user has chosen to show or hide, and in what order.
    /// Every column starts visible, so Power is visible by default whenever
    /// the workout carries power; hiding is the user's decision, never the
    /// app's. Persisted so the choice survives switching workouts, switching
    /// to Recorded Laps and back, and relaunching. It starts from the saved
    /// choice, so the table is never laid out with the default columns first.
    @State private var columnCustomization = SplitTableColumn.savedCustomization()
    /// The splits to copy. Selecting one does not move the replay.
    @State private var selection: Set<RunSplit.ID> = []
    @AppStorage(SplitTableColumn.customizationDefaultsKey)
    private var storedColumnCustomization: Data = Data()

    var body: some View {
        let activeSplitID = currentSplitIndex.flatMap { index in
            index >= 0 && index < splits.count ? splits[index].id : nil
        }
        // Sized to the headers and values this table draws in the active language.
        let widths = SplitTableColumnWidths.measure(
            splits: splits, columns: columns, gradeAdjustedPaces: gradeAdjustedPaces
        )

        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            if let idx = currentSplitIndex, idx >= 0, idx < splits.count {
                let split = splits[idx]
                currentSplitBanner(split)
            }

            Table(splits, selection: $selection, columnCustomization: $columnCustomization) {
                Group {
                    TableColumn("Split") { (split: RunSplit) in
                        HStack(spacing: AppDesign.Spacing.small) {
                            Image(systemName: "circle.fill")
                                .font(AppDesign.Typography.compactLabel)
                                .foregroundStyle(AppDesign.comparisonOrange)
                                .opacity(split.id == activeSplitID ? 1 : 0)
                                .accessibilityHidden(true)
                            Text("\(split.splitIndex)")
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            "Split \(split.splitIndex), distance \(DisplayFormatter.formatDistanceKm(split.distanceMeters)), elapsed \(split.formattedElapsed), active \(split.formattedActive), active pace \(split.formattedPace)"
                        )
                    }
                    .width(50)
                    .customizationID(SplitTableColumn.split.rawValue)

                    TableColumn("Distance") { (split: RunSplit) in
                        Text(DisplayFormatter.formatDistanceKm(split.distanceMeters))
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.distance), ideal: widths.width(.distance))
                    .customizationID(SplitTableColumn.distance.rawValue)

                    TableColumn("Elapsed") { (split: RunSplit) in
                        Text(split.formattedElapsed)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.elapsed), ideal: widths.width(.elapsed))
                    .customizationID(SplitTableColumn.elapsed.rawValue)

                    TableColumn("Active") { (split: RunSplit) in
                        Text(split.formattedActive)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.active), ideal: widths.width(.active))
                    .customizationID(SplitTableColumn.active.rawValue)

                    TableColumn("Moving (est.)") { (split: RunSplit) in
                        Text(split.formattedMoving)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.moving), ideal: widths.width(.moving))
                    .customizationID(SplitTableColumn.moving.rawValue)

                    TableColumn("Moving Pace (est.)") { (split: RunSplit) in
                        Text(split.formattedMovingPace)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.movingPace), ideal: widths.width(.movingPace))
                    .customizationID(SplitTableColumn.movingPace.rawValue)

                    TableColumn("Active Pace") { (split: RunSplit) in
                        Text(split.formattedPace)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.activePace), ideal: widths.width(.activePace))
                    .customizationID(SplitTableColumn.activePace.rawValue)
                }

                // `Group` is what lets this table exceed ten columns.
                // TableColumnBuilder caps DIRECT children at ten; the table
                // itself has no such limit, so grouping raises the ceiling
                // without changing rendering or column order.
                Group {
                    TableColumn("Elapsed Pace") { (split: RunSplit) in
                        Text(split.formattedElapsedPace)
                            .monospacedDigit()
                    }
                    .width(min: widths.width(.elapsedPace), ideal: widths.width(.elapsedPace))
                    .customizationID(SplitTableColumn.elapsedPace.rawValue)

                    if columns.contains(.power) {
                        TableColumn("Power") { (split: RunSplit) in
                            optionalPower(split.averagePowerWatts)
                        }
                        .width(min: widths.width(.power), ideal: widths.width(.power))
                        .customizationID(SplitTableColumn.power.rawValue)
                    }

                    TableColumn("HR") { (split: RunSplit) in
                        optionalBPM(split.averageHeartRateBPM)
                    }
                    .width(min: widths.width(.heartRate), ideal: widths.width(.heartRate))
                    .customizationID(SplitTableColumn.heartRate.rawValue)

                    TableColumn("Elev") { (split: RunSplit) in
                        optionalElev(split.elevationGainMeters)
                    }
                    .width(min: widths.width(.elevation), ideal: widths.width(.elevation))
                    .customizationID(SplitTableColumn.elevation.rawValue)

                    if columns.contains(.gradeAdjustedPace) {
                        TableColumn("Grade-Adj. (est.)") { (split: RunSplit) in
                            optionalGradeAdjustedPace(gradeAdjustedPaces[split.id])
                        }
                        .width(min: widths.width(.gradeAdjustedPace), ideal: widths.width(.gradeAdjustedPace))
                        .customizationID(SplitTableColumn.gradeAdjustedPace.rawValue)
                    }
                }
            }
            .playsReplayWithSpace()
            .offersSelectedRows(CopiedRows.splits(splits, selection: selection))
            .onChange(of: columnCustomization) { _, updated in
                storedColumnCustomization =
                    (try? JSONEncoder().encode(updated)) ?? Data()
            }
        }
    }

    private func currentSplitBanner(_ split: RunSplit) -> some View {
        let times = Group {
            Text("Active \(split.formattedActive)")
            Text("Moving (est.) \(split.formattedMoving)")
            Text("Elapsed \(split.formattedElapsed)")
        }
        return HStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: "flag.fill")
                .foregroundStyle(AppDesign.comparisonOrange)
            Text("Current: Split \(split.splitIndex)")
            // A narrow window puts the times on their own line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppDesign.Spacing.small) {
                    Text("Active pace \(split.formattedPace)")
                    times
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                    Text("Active pace \(split.formattedPace)")
                    HStack(spacing: AppDesign.Spacing.small) { times }
                }
            }
        }
        .font(AppDesign.Typography.compactMetric.monospacedDigit())
        .padding(AppDesign.Spacing.small)
        .background(AppDesign.comparisonOrange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.small))
        .overlay(
            RoundedRectangle(cornerRadius: AppDesign.Radius.small)
                .strokeBorder(AppDesign.comparisonOrange.opacity(0.3), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Current split \(split.splitIndex)")
        .accessibilityValue(
            "Active pace \(split.formattedPace), active time \(split.formattedActive), elapsed time \(split.formattedElapsed)"
        )
    }

    @ViewBuilder
    private func optionalGradeAdjustedPace(_ value: Double?) -> some View {
        if let value {
            Text(DisplayFormatter.formatPaceShort(value))
                .monospacedDigit()
        } else {
            Text("—").foregroundStyle(.quaternary)
        }
    }

    @ViewBuilder
    private func optionalPower(_ value: Double?) -> some View {
        if let value {
            Text(DisplayFormatter.formatPower(value))
                .monospacedDigit()
        } else {
            Text("—").foregroundStyle(.quaternary)
        }
    }

    @ViewBuilder
    private func optionalBPM(_ value: Double?) -> some View {
        if let value {
            Text(DisplayFormatter.formatHeartRate(value))
                .monospacedDigit()
        } else {
            Text("—").foregroundStyle(.quaternary)
        }
    }

    @ViewBuilder
    private func optionalElev(_ value: Double?) -> some View {
        if let value {
            Text(DisplayFormatter.formatMeters(value, signed: true))
                .monospacedDigit()
        } else {
            Text("—").foregroundStyle(.quaternary)
        }
    }
}

// MARK: - Recorded laps

private struct RecordedLapsTableView: View {
    let recordedLaps: [RecordedLap]
    var currentRecordedLapIndex: Int? = nil
    var onSeekToRecordedLap: ((RecordedLap) -> Void)? = nil

    @State private var selection: RecordedLap.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            if let idx = currentRecordedLapIndex, idx >= 0, idx < recordedLaps.count {
                currentLapBanner(recordedLaps[idx])
            }

            // TableColumnBuilder caps direct children at ten, so the columns
            // are in two groups.
            Table(recordedLaps, selection: $selection) {
                Group {
                    TableColumn("") { (lap: RecordedLap) in
                        Image(systemName: "circle.fill")
                            .font(AppDesign.Typography.compactLabel)
                            .foregroundStyle(AppDesign.primaryBlue)
                            .opacity(isCurrentLap(lap) ? 1 : 0)
                            // The banner above names the current lap.
                            .accessibilityHidden(true)
                    }
                    .width(16)
                    TableColumn("Lap") { (lap: RecordedLap) in
                        Text("\(lap.lapIndex)").monospacedDigit()
                    }
                    .width(min: 28, ideal: 32)
                    TableColumn("Trigger") { (lap: RecordedLap) in
                        Text(lap.trigger.displayName)
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Distance") { (lap: RecordedLap) in
                        metric(DisplayFormatter.formatDistanceKm(lap.distanceMeters))
                    }
                    TableColumn("Elapsed") { (lap: RecordedLap) in metric(lap.formattedElapsed) }
                    TableColumn("Active") { (lap: RecordedLap) in metric(lap.formattedActive) }
                }
                Group {
                    TableColumn("Moving (est.)") { (lap: RecordedLap) in metric(lap.formattedMoving) }
                    TableColumn("Active Pace") { (lap: RecordedLap) in metric(lap.formattedActivePace) }
                    TableColumn("Moving Pace (est.)") { (lap: RecordedLap) in metric(lap.formattedMovingPace) }
                    TableColumn("HR") { (lap: RecordedLap) in
                        if let hr = lap.averageHeartRateBPM {
                            metric(DisplayFormatter.formatHeartRate(hr))
                        } else {
                            metric("—").foregroundStyle(.quaternary)
                        }
                    }
                    TableColumn("Elev") { (lap: RecordedLap) in
                        if let elev = lap.elevationGainMeters {
                            metric(DisplayFormatter.formatMeters(elev, signed: true))
                        } else {
                            metric("—").foregroundStyle(.quaternary)
                        }
                    }
                }
            }
            .playsReplayWithSpace()
            .offersSelectedRows(CopiedRows.recordedLaps(recordedLaps, selection: selection))
            // Selecting a lap seeks; Return and a double click seek to it again,
            // and the context menu seeks to the lap it was opened on.
            .onChange(of: selection) { _, id in
                if let lap = lap(for: id) { onSeekToRecordedLap?(lap) }
            }
            .contextMenu(forSelectionType: RecordedLap.ID.self) { ids in
                if let lap = lap(for: ids.first) {
                    Button("Seek to Lap Start") { onSeekToRecordedLap?(lap) }
                }
            } primaryAction: { ids in
                if let lap = lap(for: ids.first) { onSeekToRecordedLap?(lap) }
            }
            .help("Click a recorded lap to seek replay to that lap start. Replay pauses first.")
        }
    }

    private func lap(for id: RecordedLap.ID?) -> RecordedLap? {
        guard let id else { return nil }
        return recordedLaps.first { $0.id == id }
    }

    private func metric(_ text: String) -> some View {
        Text(text)
            .font(AppDesign.Typography.compactMetric.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func isCurrentLap(_ lap: RecordedLap) -> Bool {
        guard let idx = currentRecordedLapIndex,
              idx >= 0,
              idx < recordedLaps.count
        else { return false }
        return recordedLaps[idx].id == lap.id
    }

    private func currentLapBanner(_ lap: RecordedLap) -> some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: "flag.checkered")
                .foregroundStyle(AppDesign.primaryBlue)
            Text("Current: Recorded lap \(lap.lapIndex)")
                .font(AppDesign.Typography.compactMetric)
            Text(lap.trigger.displayName)
                .font(AppDesign.Typography.compactMetric)
            Text("Active \(lap.formattedActive)")
                .font(AppDesign.Typography.compactMetric.monospacedDigit())
            Text("Moving (est.) \(lap.formattedMoving)")
                .font(AppDesign.Typography.compactMetric.monospacedDigit())
        }
        .padding(AppDesign.Spacing.small)
        .background(AppDesign.primaryBlue.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.small))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Current recorded lap \(lap.lapIndex)")
    }
}
