import SwiftUI
import RunPlayCore

/// Compact panel showing metrics at the current replay position.
struct CurrentMetricsPanel: View {
    let metrics: SelectedMetrics
    let hasHeartRate: Bool
    let hasCadence: Bool
    var hasPower: Bool = false

    var body: some View {
        HStack(spacing: AppDesign.Spacing.large) {
            // The end of the row is out of sight in a narrow window.
            MetricDisplay(label: studioLocalized("Distance"), value: metrics.formattedDistance, icon: "ruler", color: AppDesign.MetricColor.distance)
            MetricDisplay(label: studioLocalized("Active"), value: metrics.formattedActive, icon: "timer", color: AppDesign.MetricColor.duration)
                .help("Active time remains fixed during recording gaps.")
            MetricDisplay(label: studioLocalized("Pace"), value: metrics.formattedPace, icon: "speedometer", color: AppDesign.MetricColor.pace)
                .help("Pace uses active time.")

            if hasHeartRate {
                MetricDisplay(label: studioLocalized("HR"), value: metrics.formattedHeartRate, icon: "heart.fill", color: AppDesign.MetricColor.heartRate)
            }

            MetricDisplay(label: studioLocalized("Elev"), value: metrics.formattedElevation, icon: "mountain.2", color: AppDesign.MetricColor.elevation)
            MetricDisplay(label: studioLocalized("Elapsed"), value: metrics.formattedElapsed, icon: "clock", color: AppDesign.MetricColor.duration)
                .help("Elapsed time follows the replay clock and includes recording gaps.")
            MetricDisplay(label: studioLocalized("Moving (est.)"), value: metrics.formattedMoving, icon: "figure.run", color: AppDesign.MetricColor.duration)
                .help("Moving time is estimated from route movement. Uncertain active time counts as moving.")
            MetricDisplay(label: studioLocalized("Stopped (est.)"), value: metrics.formattedStopped, icon: "figure.stand", color: .secondary)
                .help("Stopped time is an estimate of stationary active recording time.")

            if hasCadence {
                MetricDisplay(label: studioLocalized("Cad"), value: metrics.formattedCadence, icon: "shoeprints.fill", color: AppDesign.MetricColor.cadence)
            }

            if hasPower {
                MetricDisplay(label: studioLocalized("Power"), value: metrics.formattedPower, icon: "bolt.fill", color: AppDesign.MetricColor.power)
                    .help("Running power in watts at the replay position.")
            }

            MetricDisplay(label: studioLocalized("Split"), value: metrics.formattedSplit, icon: "flag", color: AppDesign.MetricColor.split)

            if metrics.isInRecordingGap {
                Label("Paused", systemImage: "pause.fill")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(AppDesign.comparisonOrange)
                    .padding(.horizontal, AppDesign.Spacing.small)
                    .padding(.vertical, AppDesign.Spacing.xSmall)
                    .background(AppDesign.comparisonOrange.opacity(0.12), in: Capsule())
                    .help("Recording gap: elapsed time is advancing while active time and distance remain fixed.")
                    .accessibilityLabel("Paused")
                    .accessibilityHint("Recording gap: elapsed time is advancing while active time and distance remain fixed")
            }

            if let state = metrics.movementState, !metrics.isInRecordingGap {
                Label(metrics.movementStateLabel, systemImage: state == .stopped ? "stop.circle.fill" : "figure.run")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(state == .stopped ? AppDesign.comparisonOrange : .secondary)
                    .accessibilityLabel(studioLocalized("Estimated movement state: \(metrics.movementStateLabel)"))
            }
        }
    }
}
