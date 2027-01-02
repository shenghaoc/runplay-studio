import SwiftUI
import RunPlayCore

/// Collapsible running-power and dynamics detail panel for the Charts tab.
///
/// Numeric summary only — running dynamics deliberately stay off the main
/// charts. VoiceOver reads combined label/value rows; nothing here announces
/// per replay frame, and colour never carries meaning alone (rows are plain
/// label/value text).
struct RunningDynamicsPanel: View {
    let workout: RunWorkout
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
                ForEach(RunningDynamicsPanel.rows(for: workout), id: \.label) { row in
                    HStack {
                        Text(row.label)
                        Spacer()
                        Text(row.value).monospacedDigit()
                    }
                    .font(AppDesign.Typography.compactMetric)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                }

                if let provenance = RunningDynamicsPanel.provenanceText(for: workout) {
                    Text(provenance)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                }

                ForEach(workout.developerFieldSummary?.notes ?? [], id: \.self) { note in
                    Text(note)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, AppDesign.Spacing.small)
        } label: {
            Label(RunningDynamicsPanel.title(for: workout), systemImage: "bolt.horizontal")
                .font(AppDesign.Typography.compactMetric)
        }
        .padding(.horizontal)
        .accessibilityHint("Running power and dynamics summary with source provenance")
    }

    /// Pure row derivation so the panel's content is unit-testable.
    static func rows(for workout: RunWorkout) -> [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        let summary = workout.summary
        if let value = summary.averagePowerWatts {
            rows.append((studioLocalized("Average Power"), DisplayFormatter.formatPower(value)))
        }
        if let value = summary.maxPowerWatts {
            rows.append((studioLocalized("Max Power"), DisplayFormatter.formatPower(value)))
        }
        if let value = summary.best20MinutePowerWatts {
            rows.append((studioLocalized("Best 20 min Power"), DisplayFormatter.formatPower(value)))
        }
        if let value = summary.averageGroundContactTimeMilliseconds {
            rows.append((studioLocalized("Average Ground Contact Time"), DisplayFormatter.formatGroundContactTime(value)))
        }
        if let value = summary.averageVerticalOscillationMillimeters {
            rows.append((studioLocalized("Average Vertical Oscillation"), DisplayFormatter.formatVerticalOscillation(value)))
        }
        if let value = summary.averageVerticalRatioPercent {
            rows.append((studioLocalized("Average Vertical Ratio"), DisplayFormatter.formatVerticalRatio(value)))
        }
        if let value = summary.averageStanceTimeBalancePercent {
            rows.append((studioLocalized("Average Stance Time Balance"), DisplayFormatter.formatStanceTimeBalance(value)))
        }
        if let value = summary.averageStepLengthMeters {
            rows.append((studioLocalized("Average Step Length"), DisplayFormatter.formatStepLength(value)))
        }
        return rows
    }

    static func title(for workout: RunWorkout) -> String {
        let count = rows(for: workout).count
        return count == 0
            ? studioLocalized("Power & Running Dynamics")
            : studioLocalized("Power & Running Dynamics (\(count) metrics)")
    }

    /// Which device or application produced the power and dynamics data.
    /// Each metric's origin is stated independently: the most common
    /// hardware writes both natively, a pod or Connect IQ app supplies
    /// developer fields, and a mixed file states both.
    static func provenanceText(for workout: RunWorkout) -> String? {
        var parts: [String] = []

        func powerPart() -> String? {
            guard let summary = workout.developerFieldSummary else {
                // Only a FIT file has a native power field to name.
                return workout.source == .fit && workout.hasPowerData
                    ? studioLocalized("Power from the watch's native power field.")
                    : nil
            }
            if summary.powerSourceIsNativeRecordField {
                return studioLocalized("Power from the watch's native power field.")
            }
            if let index = summary.powerSourceDeveloperDataIndex {
                let application = summary.sources.first { $0.developerDataIndex == index }
                if let applicationID = application?.applicationIDHex {
                    return studioLocalized("Power from developer data index \(index) (application id \(applicationID)).")
                }
                return studioLocalized("Power from developer data index \(index).")
            }
            return nil
        }

        func dynamicsPart() -> String? {
            guard let summary = workout.developerFieldSummary else { return nil }
            if summary.dynamicsSourceIsNativeRecordField {
                return studioLocalized("Running dynamics from the watch's native record fields.")
            }
            let carriesDeveloperDynamics = summary.fields.contains {
                $0.mappedMetric != nil
                    && $0.mappedMetric != "powerWatts"
                    && $0.sampleCount > 0
            }
            if let index = summary.powerSourceDeveloperDataIndex,
               carriesDeveloperDynamics,
               summary.sources.first(where: { $0.developerDataIndex == index }) != nil {
                return studioLocalized("Running dynamics from developer data index \(index).")
            }
            if carriesDeveloperDynamics {
                return studioLocalized("Running dynamics from developer data.")
            }
            return nil
        }

        parts.append(contentsOf: [powerPart(), dynamicsPart()].compactMap { $0 })
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }
}
