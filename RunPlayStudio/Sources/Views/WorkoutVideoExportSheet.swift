import AVKit
import Foundation
import RunPlayCore
import SwiftUI
import UniformTypeIdentifiers

/// Configuration sheet for deterministic offline route-replay MP4 export.
struct WorkoutVideoExportSheet: View {
    @Bindable var viewModel: WorkoutVideoExportViewModel
    var onDismiss: () -> Void
    var onExported: (URL) -> Void
    @State private var showingExporter = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 20) {
                controls
                    .frame(width: 300, alignment: .topLeading)
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(20)
            Divider()
            statusArea
            footer
        }
        .frame(minWidth: 900, minHeight: 640)
        .task {
            viewModel.onAppear()
            await viewModel.updateAvailabilityProbe()
        }
        .onDisappear {
            viewModel.dismissCleanup()
        }
        .onChange(of: viewModel.phase) { _, newPhase in
            if newPhase == .completed, let file = viewModel.savedFile {
                onExported(file)
                onDismiss()
            }
        }
        // A cancelled panel reports nothing, so the video stays ready.
        .fileExporter(
            isPresented: $showingExporter,
            document: viewModel.encodedVideoURL.map(ExportFileDocument.init(fileURL:)),
            contentType: .mpeg4Movie,
            defaultFilename: videoFilename
        ) { viewModel.finishSaving($0) }
        .fileDialogCustomizationID("export-video")
    }

    private var header: some View {
        HStack {
            Text("Export Route Replay")
                .font(.title2.weight(.semibold))
            Spacer()
        }
        .padding(20)
    }

    private var controls: some View {
        Form {
            Section("Video Length") {
                VideoLengthPicker(
                    duration: $viewModel.configuration.duration,
                    isDisabled: viewModel.isExporting
                )
                .accessibilityHint("Compresses the full workout elapsed timeline into the selected length")
            }

            Section {
                Picker("Appearance", selection: $viewModel.configuration.appearance) {
                    ForEach(PNGSummaryExportAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(viewModel.isExporting)
                .accessibilityLabel("Export appearance")
            }

            Section {
                Picker("Route Color", selection: $viewModel.configuration.routeColorMode) {
                    ForEach(WorkoutRouteColorMode.allCases, id: \.self) { mode in
                        Text(mode.displayName)
                            .tag(mode)
                            .disabled(!viewModel.isModeAvailable(mode))
                    }
                }
                .disabled(viewModel.isExporting || viewModel.isLoadingAvailability)
                .accessibilityLabel("Route color mode")

                if viewModel.isLoadingAvailability {
                    Text("Checking metric availability…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(
                        WorkoutRouteColorMode.allCases.filter { $0 != .solid },
                        id: \.self
                    ) { mode in
                        if !viewModel.isModeAvailable(mode) {
                            RouteColorModeUnavailableNote(mode: mode)
                        }
                    }
                }
            }

            Section("Output") {
                LabeledContent("Container", value: "MP4")
                LabeledContent("Codec", value: "H.264")
                LabeledContent("Resolution", value: viewModel.outputResolutionText)
                LabeledContent("Frame rate", value: viewModel.outputFrameRateText)
                LabeledContent("Audio", value: studioLocalized("None"))
            }
        }
        .formStyle(.grouped)
    }

    private var statusArea: some View {
        ExportStatusArea {
            if let mapFailure = viewModel.mapFailureMessage {
                VideoExportMapFailureNotice(message: mapFailure, model: viewModel)
            }
            if let error = viewModel.errorMessage {
                VideoExportErrorNotice(message: error, model: viewModel) {
                    if viewModel.canSave {
                        showingExporter = true
                    } else {
                        exportVideo()
                    }
                }
            }
            if viewModel.hasExportStatus {
                ExportStatusLine(
                    isBusy: viewModel.isBusy,
                    text: statusText,
                    accessibilityLabel: statusAccessibilityLabel
                )
            }
            VideoExportProgressBar(model: viewModel)
        }
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.player == nil {
                Text("Poster Preview")
                    .font(.headline)
            } else {
                Text("Finished Video")
                    .font(.headline)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(AppDesign.panelBackground)

                if let player = viewModel.player {
                    VideoPlayer(player: player)
                        .aspectRatio(viewModel.outputAspectRatio, contentMode: .fit)
                        .padding(12)
                } else if let image = viewModel.posterImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(12)
                        .opacity(viewModel.isPreparingPoster ? 0.55 : 1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(viewModel.posterAccessibilityLabel)
                } else if viewModel.isPreparingPoster {
                    ProgressView("Preparing map and preview…")
                } else if viewModel.mapFailureMessage != nil {
                    Text("Map preview unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Preview will appear here")
                        .foregroundStyle(.secondary)
                }

                if viewModel.isPreparingPoster, viewModel.posterImage != nil {
                    ProgressView()
                        .controlSize(.regular)
                        .accessibilityLabel("Preparing map and preview…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )

            if let video = viewModel.sharedVideo {
                draggableFile(video)
            }
        }
    }

    /// The player takes the mouse itself, so the file is dragged from here.
    private func draggableFile(_ video: SharedReplayVideo) -> some View {
        HStack(spacing: AppDesign.Spacing.small) {
            // SwiftUI has no view for the icon of a file type.
            Image(nsImage: NSWorkspace.shared.icon(for: .mpeg4Movie))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(videoFilename)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .draggable(DraggedReplayVideo(video: video.video))
        // A move would take the file away from Save and Share.
        .dragConfiguration(DragConfiguration(allowMove: false))
        .help("Drag the video to Finder, Mail or Messages")
    }

    private var footer: some View {
        HStack {
            if viewModel.isExporting {
                Button("Cancel Export") {
                    viewModel.cancelExport()
                }
                .disabled(viewModel.isCancelling)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel video export")
            } else {
                Button {
                    viewModel.cancel()
                    onDismiss()
                } label: {
                    if viewModel.sharedVideo == nil {
                        Text("Cancel")
                    } else {
                        Text("Close")
                    }
                }
                .keyboardShortcut(.cancelAction)
            }
            Spacer()
            if let video = viewModel.sharedVideo {
                ShareLink(item: video, preview: SharePreview(videoFilename)) {
                    Text("Share…")
                }
                .accessibilityLabel("Share video")
                .accessibilityHint("Opens the share menu for the finished route replay MP4")
                Button("Save…") {
                    showingExporter = true
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Save video")
                .accessibilityHint("Asks where to save the finished route replay MP4")
            } else {
                Button("Export Video…") {
                    exportVideo()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canExport)
                .accessibilityLabel("Export video")
                .accessibilityHint("Encodes the offline route replay MP4, then lets you save or share it")
            }
        }
        .padding(20)
    }

    /// The finished video's own name, so saving and sharing offer one name.
    private var videoFilename: String {
        viewModel.encodedVideoURL?.lastPathComponent ?? viewModel.defaultFilename()
    }

    private var statusText: String {
        if viewModel.isCancelling {
            return WorkoutVideoExportPhase.cancelling.displayName
        }
        if viewModel.isExporting, viewModel.progress.totalFrames > 0 {
            return "\(viewModel.phase.displayName) · \(viewModel.progress.completedFrames)/\(viewModel.progress.totalFrames)"
        }
        if viewModel.sharedVideo != nil {
            return studioLocalized("Ready to save or share")
        }
        return viewModel.phase.displayName
    }

    private var statusAccessibilityLabel: String {
        if viewModel.isCancelling {
            return studioLocalized("Cancelling video export and removing temporary output")
        }
        if viewModel.isExporting, viewModel.progress.totalFrames > 0 {
            return studioLocalized("Encoding video \(viewModel.progress.completedFrames) of \(viewModel.progress.totalFrames) frames, \(viewModel.progress.percentComplete) percent complete")
        }
        return studioLocalized("Export status \(statusText)")
    }

    private func exportVideo() {
        Task { await viewModel.export() }
    }
}
