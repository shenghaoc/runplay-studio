import RunPlayCore
import SwiftUI

/// The export state that the video export form sections show.
protocol VideoExportStatusModel: AnyObject {
    var isPreviewFailure: Bool { get }
    var canRetryPreview: Bool { get }
    var canExport: Bool { get }
    /// A finished video is still there, so a failed save can be tried again.
    var canSave: Bool { get }
    var isExporting: Bool { get }
    var isBusy: Bool { get }
    var progress: WorkoutVideoExportProgress { get }
    func retryMap()
    func retryPreview()
}

extension WorkoutVideoExportViewModel: VideoExportStatusModel {}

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

/// Why the export map could not be prepared, with a retry.
struct VideoExportMapFailureSection<Model: VideoExportStatusModel>: View {
    let message: String
    let model: Model

    var body: some View {
        Section("Map unavailable") {
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry") {
                model.retryMap()
            }
            .disabled(model.isExporting)
        }
    }
}

/// A failed preview or export, with the matching retry.
struct VideoExportErrorSection<Model: VideoExportStatusModel>: View {
    let message: String
    let model: Model
    /// Saves the finished video again, or exports again when there is none.
    let tryAgain: () -> Void

    var body: some View {
        Section(model.isPreviewFailure ? "Preview failed" : "Export failed") {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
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

/// The export status line and, while encoding, the frame progress.
struct VideoExportStatusSection<Model: VideoExportStatusModel>: View {
    let model: Model
    let statusText: String
    let statusAccessibilityLabel: String
    /// Spoken name of the encoding progress bar.
    let progressLabel: Text

    var body: some View {
        Section {
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    if model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(statusAccessibilityLabel)

            if model.isExporting, model.progress.totalFrames > 0 {
                ProgressView(
                    value: Double(model.progress.completedFrames),
                    total: Double(model.progress.totalFrames)
                )
                .accessibilityLabel(progressLabel)
                .accessibilityValue(
                    "\(model.progress.completedFrames) of \(model.progress.totalFrames) frames, \(model.progress.percentComplete) percent"
                )
            }
        }
    }
}
