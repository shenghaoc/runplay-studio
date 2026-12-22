import RunPlayCore
import SwiftUI

/// Heart-rate settings (Settings pane): the user's maximum heart rate and where
/// each zone starts.
struct HeartRateSettingsView: View {
    @AppStorage(HeartRateZoneSettings.defaultsKey) private var settings = HeartRateZoneSettings()
    /// What the maximum field holds, which can be unusable while the user types.
    @State private var enteredMaximum: Int?

    var body: some View {
        Form {
            maximumSection
            zonesSection
        }
        .formStyle(.grouped)
        .onAppear { enteredMaximum = settings.maximumBPM }
        .onChange(of: enteredMaximum) { _, entered in
            if entered.map(HeartRateZones.maximumRange.contains) ?? true {
                settings.maximumBPM = entered
            }
        }
    }

    private var maximumSection: some View {
        Section {
            TextField(
                "Maximum heart rate (bpm)",
                value: $enteredMaximum,
                format: .number.grouping(.never),
                prompt: Text("Not set")
            )
            if let enteredMaximum, !HeartRateZones.maximumRange.contains(enteredMaximum) {
                Text("Enter a value from \(HeartRateZones.maximumRange.lowerBound) to \(HeartRateZones.maximumRange.upperBound) bpm.")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Maximum")
        } footer: {
            Text("Enter your own maximum, for example from a test or a race. RunPlay Studio does not estimate it from your age or your runs.")
        }
    }

    private var zonesSection: some View {
        Section {
            ForEach(0..<HeartRateZones.count, id: \.self) { index in
                Stepper(value: $settings.lowerPercents[index], in: settings.allowedPercents(forZoneAt: index)) {
                    LabeledContent(HeartRateZoneRow.zoneName(index)) {
                        Text(startText(forZoneAt: index)).monospacedDigit()
                    }
                }
            }
            Button("Use Default Limits") {
                settings.lowerPercents = HeartRateZones.defaultLowerPercents
            }
            .disabled(settings.lowerPercents == HeartRateZones.defaultLowerPercents)
        } header: {
            Text("Zones")
        } footer: {
            Text("Each zone starts at a percentage of your maximum and ends where the next one starts. The settings stay on this Mac.")
        }
    }

    private func startText(forZoneAt index: Int) -> String {
        let percent = (Double(settings.lowerPercents[index]) / 100).formatted(.percent.precision(.fractionLength(0)))
        guard let zones = settings.zones else { return studioLocalized("from \(percent)") }
        let limit = DisplayFormatter.formatHeartRate(Double(zones.lowerLimits[index]))
        return studioLocalized("from \(percent) (\(limit))")
    }
}
