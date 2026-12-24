import RunPlayCore
import SwiftUI

/// One line of the heart-rate zones panel.
struct HeartRateZoneRow: Equatable {
    let name: String
    let range: String
    let seconds: Double
    let share: Double

    var timeText: String { DisplayFormatter.formatElapsed(seconds) }
    var shareText: String { share.formatted(.percent.precision(.fractionLength(0))) }

    static func zoneName(_ index: Int) -> String {
        studioLocalized("Zone \(index + 1)")
    }

    /// Below zone 1, each zone, then the time without a reading. The shares add
    /// up to the run's active time.
    static func rows(times: HeartRateZoneTimes, zones: HeartRateZones) -> [HeartRateZoneRow] {
        func row(_ name: String, _ range: String, _ seconds: Double) -> HeartRateZoneRow {
            HeartRateZoneRow(name: name, range: range, seconds: seconds, share: seconds / times.activeSeconds)
        }
        let limits = zones.lowerLimits
        let zoneRows = limits.indices.map { index in
            let range = index + 1 < limits.count
                ? studioLocalized("\(limits[index])–\(limits[index + 1] - 1) bpm")
                : studioLocalized("\(limits[index]) bpm and above")
            return row(zoneName(index), range, times.zoneSeconds[index])
        }
        return [row(studioLocalized("Below Zone 1"), studioLocalized("under \(limits[0]) bpm"), times.belowZone1Seconds)]
            + zoneRows
            + [row(studioLocalized("No reading"), "", times.withoutReadingSeconds)]
    }
}

/// Time in each heart-rate zone for one run, on the Charts tab.
struct HeartRateZonesPanel: View {
    let workout: RunWorkout
    let timeline: WorkoutTimeline

    @AppStorage(HeartRateZoneSettings.defaultsKey) private var settings = HeartRateZoneSettings()
    @AppStorage(SettingsPane.defaultsKey) private var settingsPane = SettingsPane.elevation
    @Environment(\.openSettings) private var openSettings
    @State private var rows: [HeartRateZoneRow] = []

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Heart Rate Zones")
                .font(AppDesign.Typography.sectionHeadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if settings.zones == nil {
                prompt
            } else {
                table
            }
        }
        .padding(.horizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Derived here and not in `body`, which replay evaluates often.
        .onChange(of: RowInputs(settings: settings, workout: workout), initial: true) {
            rows = makeRows()
        }
    }

    /// What the rows depend on.
    private struct RowInputs: Equatable {
        let settings: HeartRateZoneSettings
        let workoutID: UUID
        let pointCount: Int

        init(settings: HeartRateZoneSettings, workout: RunWorkout) {
            self.settings = settings
            workoutID = workout.id
            pointCount = workout.routePoints.count
        }
    }

    private func makeRows() -> [HeartRateZoneRow] {
        guard let zones = settings.zones,
              let times = HeartRateZoneTimes(workout: workout, timeline: timeline, zones: zones)
        else { return [] }
        return HeartRateZoneRow.rows(times: times, zones: zones)
    }

    private var prompt: some View {
        HStack(spacing: AppDesign.Spacing.medium) {
            Text("Set your maximum heart rate to see the time in each zone.")
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
            Button("Open Heart Rate Settings…") {
                settingsPane = .heartRate
                openSettings()
            }
        }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            ForEach(rows, id: \.name) { row in
                HStack(spacing: AppDesign.Spacing.medium) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.name)
                        if !row.range.isEmpty {
                            Text(row.range)
                                .font(AppDesign.Typography.compactLabel)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: 96, alignment: .leading)
                    // The numbers beside it say the same.
                    ProgressView(value: min(1, max(0, row.share)))
                        .tint(AppDesign.MetricColor.heartRate)
                        .accessibilityHidden(true)
                    Text(row.timeText)
                        .frame(minWidth: 56, alignment: .trailing)
                    Text(row.shareText)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .font(AppDesign.Typography.compactMetric.monospacedDigit())
                .accessibilityElement(children: .combine)
            }
            Text("Share of active time. Pauses are not included.")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
        }
    }
}
