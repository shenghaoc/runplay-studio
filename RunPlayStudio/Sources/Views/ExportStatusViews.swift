import RunPlayCore
import SwiftUI

/// The segmented control that sets the length of an exported video.
struct VideoLengthPicker: View {
    @Binding var duration: WorkoutVideoDuration
    let isDisabled: Bool

    var body: some View {
        Picker("Video Length", selection: $duration) {
            ForEach(WorkoutVideoDuration.allCases, id: \.self) { duration in
                Text("\(duration.seconds) sec")
                    .accessibilityLabel(duration.displayName)
                    .tag(duration)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(isDisabled)
        .accessibilityLabel("Video length")
    }
}

/// The problems and the status of an export sheet. They stay just above its
/// buttons, because in the scrolling form they would be out of sight.
struct ExportStatusArea<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top], 20)
    }
}

/// A problem in an export sheet, with the buttons that can solve it.
struct ExportNotice<Actions: View>: View {
    let title: Text
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.Spacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }
}

/// The status line of an export sheet.
struct ExportStatusLine: View {
    let isBusy: Bool
    let text: String
    let accessibilityLabel: String

    var body: some View {
        HStack(spacing: 8) {
            Text("Status")
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            Text(text)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Why the export map could not be prepared, with a retry.
struct VideoExportMapFailureNotice: View {
    let message: String
    let model: WorkoutVideoExportViewModel

    var body: some View {
        ExportNotice(title: Text("Map unavailable"), message: message) {
            Button("Retry") {
                model.retryMap()
            }
            .disabled(model.isExporting)
        }
    }
}

/// A failed preview, export or save, with the matching retry.
struct VideoExportErrorNotice: View {
    let message: String
    let model: WorkoutVideoExportViewModel
    /// Saves the finished video again, or exports again when there is none.
    let tryAgain: () -> Void

    var body: some View {
        ExportNotice(
            title: model.isPreviewFailure ? Text("Preview failed") : Text("Export failed"),
            message: message
        ) {
            if model.isPreviewFailure {
                Button("Retry Preview") {
                    model.retryPreview()
                }
                .disabled(!model.canRetryPreview)
            } else {
                Button("Try Again…") {
                    tryAgain()
                }
                .disabled(!model.canExport && !model.canSave)
            }
        }
    }
}

/// The frame progress, while a video is encoded.
struct VideoExportProgressBar: View {
    let model: WorkoutVideoExportViewModel

    var body: some View {
        if model.isExporting, model.progress.totalFrames > 0 {
            ProgressView(
                value: Double(model.progress.completedFrames),
                total: Double(model.progress.totalFrames)
            )
            .accessibilityLabel("Encoding video")
            .accessibilityValue(
                "\(model.progress.completedFrames) of \(model.progress.totalFrames) frames, \(model.progress.percentComplete) percent"
            )
        }
    }
}
