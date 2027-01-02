import SwiftUI
import RunPlayCore

/// Panel showing detected segments as a selectable list. Selecting a
/// segment highlights it and seeks replay to its start.
struct SegmentHighlightsPanel: View {
    let segments: [SegmentHighlight]
    @Binding var selectedSegment: SegmentHighlight?
    var onSelect: ((SegmentHighlight) -> Void)?
    var onClear: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            HStack {
                Text("Segments")
                    .font(AppDesign.Typography.sectionHeadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedSegment != nil {
                    Button("Clear Selection") {
                        selectedSegment = nil
                        onClear?()
                    }
                    .font(AppDesign.Typography.compactMetric)
                    .buttonStyle(.link)
                    .help("Deselect the currently highlighted segment")
                    .accessibilityLabel("Clear Segment Selection")
                }
            }

            if segments.isEmpty {
                Text("No segments detected")
                    .font(AppDesign.Typography.secondary)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, AppDesign.Spacing.xSmall)
            } else {
                List(selection: selection) {
                    ForEach(segments) { segment in
                        SegmentRow(segment: segment)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(segment.displayTitle())
                            .accessibilityValue(segment.spokenMetrics)
                            .help(segment.clockHelp)
                    }
                }
                .playsReplayWithSpace()
                .contextMenu(forSelectionType: SegmentHighlight.ID.self) { _ in
                } primaryAction: { ids in
                    // Return or a double click seeks to the segment again.
                    if let segment = segment(for: ids.first) { onSelect?(segment) }
                }
            }
        }
    }

    private var selection: Binding<SegmentHighlight.ID?> {
        Binding(
            get: { selectedSegment?.id },
            set: { id in
                let segment = segment(for: id)
                selectedSegment = segment
                if let segment { onSelect?(segment) } else { onClear?() }
            }
        )
    }

    private func segment(for id: SegmentHighlight.ID?) -> SegmentHighlight? {
        guard let id else { return nil }
        return segments.first { $0.id == id }
    }
}

/// How a segment's time is named: a best effort is elapsed time, any other
/// segment is active time.
extension SegmentHighlight {
    var durationLabel: String {
        switch type.clock {
        case .elapsed: studioLocalized("Elapsed \(formattedDuration)")
        case .active: studioLocalized("Active \(formattedDuration)")
        }
    }

    var spokenMetrics: String {
        switch type.clock {
        case .elapsed:
            studioLocalized("\(displaySubtitle()), \(formattedDistance), elapsed time \(formattedDuration)")
        case .active:
            studioLocalized("\(displaySubtitle()), \(formattedDistance), active time \(formattedDuration)")
        }
    }

    var clockHelp: String {
        switch type.clock {
        case .elapsed: studioLocalized("Best efforts count paused time, like a race clock.")
        case .active: studioLocalized("Segment duration and pace use active time and exclude recording gaps.")
        }
    }
}

/// One segment's row: its colour-coded type, title, subtitle and metrics.
struct SegmentRow: View {
    let segment: SegmentHighlight

    var body: some View {
        // The list gives every label's icon the same width.
        Label {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                Text(segment.displayTitle())
                    .font(AppDesign.Typography.compactMetric)
                    .lineLimit(1)

                Text(segment.displaySubtitle())
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)

                HStack(spacing: AppDesign.Spacing.large) {
                    Label(segment.formattedDistance, systemImage: "ruler")
                    Label(segment.durationLabel, systemImage: "timer")
                    if !segment.formattedElevation.isEmpty {
                        Label(segment.formattedElevation, systemImage: "mountain.2")
                    }
                    if let power = segment.averagePowerWatts {
                        Label(DisplayFormatter.formatPower(power), systemImage: "bolt.fill")
                    }
                }
                .labelStyle(.titleAndIcon)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: segment.type.icon)
                .foregroundStyle(segmentColor)
        }
        .padding(.vertical, AppDesign.Spacing.xxSmall)
    }

    private var segmentColor: Color {
        switch segment.type {
        case .fastest400m, .fastest1km: return AppDesign.MetricColor.pace
        case .slowest1km: return AppDesign.MetricColor.heartRate
        case .biggestClimb: return AppDesign.MetricColor.elevation
        case .biggestDescent: return AppDesign.softPurple
        case .slowdown: return AppDesign.warmYellow
        case .custom: return .secondary
        }
    }
}
