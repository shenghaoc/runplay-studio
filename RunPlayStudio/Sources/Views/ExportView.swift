import Foundation
import SwiftUI
import RunPlayCore
import UniformTypeIdentifiers

/// Export menu/button for exporting workout data.
struct ExportView: View {
    let workout: RunWorkout
    let segments: [SegmentHighlight]
    let analysisContext: WorkoutAnalysisContext?
    /// The app's announcement policy; export outcomes are spoken through it.
    let announcementPolicy: AccessibilityAnnouncementPolicy
    /// Delivers File → Export menu-bar requests; nil keeps the toolbar menu only.
    var commandRelay: ExportCommandRelay? = nil

    @AppStorage("routeColorMode") private var storedRouteColorMode: String = WorkoutRouteColorMode.solid.rawValue
    @Environment(\.colorScheme) private var colorScheme

    @State private var exportError: String?
    @State private var showingError = false
    @State private var exportSuccess: String?
    @State private var showingSuccess = false
    @State private var pngViewModel: PNGSummaryExportViewModel?
    @State private var videoViewModel: WorkoutVideoExportViewModel?
    @State private var videoEligibility: VideoEligibilitySnapshot?
    @State private var exportDocument: ExportFileDocument?
    @State private var exportContentType: UTType = .json
    @State private var exportDefaultFilename: String?
    @State private var showingExporter = false

    private let exportService = ExportService()

    private var canExportVideo: Bool {
        videoEligibility?.key == videoEligibilityKey
            && videoEligibility?.assessment.canExport == true
    }

    var body: some View {
        Menu {
            Button(action: { exportJSON() }) {
                Label("Export Summary (JSON)", systemImage: "doc.text")
            }
            .accessibilityLabel("Export workout summary as JSON")

            Button(action: { exportSplitsCSV() }) {
                Label("Export Distance Splits (CSV)", systemImage: "tablecells")
            }
            .accessibilityLabel("Export calculated kilometer splits as CSV")

            if !workout.recordedLaps.isEmpty {
                Button(action: { exportRecordedLapsCSV() }) {
                    Label("Export Recorded Laps (CSV)", systemImage: "flag.checkered")
                }
                .accessibilityLabel("Export source-recorded laps as CSV")
            }

            Button(action: { exportSegmentsCSV() }) {
                Label("Export Segments (CSV)", systemImage: "chart.xyaxis.line")
            }
            .accessibilityLabel("Export detected segments as CSV")

            Divider()

            Button(action: { openPNGSheet() }) {
                Label("Export Summary Card (PNG)", systemImage: "photo")
            }
            .accessibilityLabel("Export summary card as PNG image")

            Button(action: { openVideoSheet() }) {
                Label("Export Route Replay (MP4)", systemImage: "square.stack.3d.down.right")
            }
            .disabled(!canExportVideo)
            .help(videoExportHelp)
            .accessibilityLabel("Export route replay as MP4 video")
            .accessibilityHint(canExportVideo
                ? studioLocalized("Opens options for offline H.264 route replay export")
                : videoExportHelp)

            Divider()

            Button(action: { exportCombinedCSV() }) {
                Label("Export All (CSV)", systemImage: "doc.plaintext")
            }
            .accessibilityLabel("Export distance splits, recorded laps, and segments as combined CSV")
        } label: {
            Label {
                Text("Export")
            } icon: {
                DecorativeMenuSymbol.image(systemName: "square.and.arrow.up")
            }
        }
        // Without an explicit label AppKit titles the button with its symbol
        // name ("chevron.pulldown"), as the Import menu did (#194).
        .accessibilityLabel("Export")
        .alert("Export Failed", isPresented: $showingError) {
            Button("OK") { exportError = nil }
        } message: {
            Text(exportError ?? studioLocalized("An unknown error occurred while exporting."))
        }
        .alert("Export Complete", isPresented: $showingSuccess) {
            Button("OK") { exportSuccess = nil }
        } message: {
            Text(exportSuccess ?? "")
        }
        .sheet(item: $pngViewModel) { viewModel in
            PNGSummaryExportSheet(
                viewModel: viewModel,
                onDismiss: {
                    pngViewModel = nil
                },
                onSaved: { filename in
                    showSuccess(savedFilename: filename)
                }
            )
        }
        .sheet(item: $videoViewModel) { viewModel in
            WorkoutVideoExportSheet(
                viewModel: viewModel,
                onDismiss: {
                    videoViewModel = nil
                },
                onExported: { filename in
                    showSuccess(savedFilename: filename, announce: false)
                }
            )
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDocument,
            contentType: exportContentType,
            defaultFilename: exportDefaultFilename
        ) { result in
            switch result {
            case .success(let url):
                showSuccess(savedFilename: url.lastPathComponent)
            case .failure(let error):
                guard !isUserFilePanelCancellation(error) else { return }
                showError(studioLocalized("Failed to save: \(error.localizedDescription)"))
            }
        }
        .blocksBackgroundCommands(
            showingError || showingSuccess || pngViewModel != nil || videoViewModel != nil
        )
        .onChange(of: commandRelay?.pendingCommand) { _, _ in
            guard let command = commandRelay?.takePendingCommand() else { return }
            perform(command)
        }
        .onChange(of: canExportVideo, initial: true) { _, canExport in
            commandRelay?.canExportRouteReplay = canExport
        }
        .task(id: videoEligibilityKey) {
            videoEligibility = nil
            let key = videoEligibilityKey
            let workout = workout
            let assessment = await Task.detached(priority: .userInitiated) {
                WorkoutVideoExportEligibility.assessment(for: workout)
            }.value
            guard !Task.isCancelled, key == videoEligibilityKey else { return }
            videoEligibility = VideoEligibilitySnapshot(
                key: key,
                assessment: assessment
            )
        }
    }

    private var videoExportHelp: String {
        guard videoEligibility?.key == videoEligibilityKey else {
            return studioLocalized("Checking whether this workout can be exported as video.")
        }
        if let unavailableHelp = videoEligibility?.assessment.unavailableHelp {
            return unavailableHelp
        }
        return studioLocalized("Export a deterministic offline H.264 MP4 of this route replay.")
    }

    private var videoEligibilityKey: VideoEligibilityKey {
        VideoEligibilityKey(
            workoutID: workout.id,
            routePointCount: workout.routePoints.count,
            firstPointID: workout.routePoints.first?.id,
            lastPointID: workout.routePoints.last?.id
        )
    }

    private func perform(_ command: ExportCommand) {
        switch command {
        case .summaryJSON: exportJSON()
        case .distanceSplitsCSV: exportSplitsCSV()
        case .recordedLapsCSV:
            guard !workout.recordedLaps.isEmpty else { return }
            exportRecordedLapsCSV()
        case .segmentsCSV: exportSegmentsCSV()
        case .summaryCardPNG: openPNGSheet()
        case .routeReplayMP4: openVideoSheet()
        case .allCSV: exportCombinedCSV()
        }
    }

    private func openPNGSheet() {
        let routeMode = WorkoutRouteColorMode(rawValue: storedRouteColorMode) ?? .solid
        let appearance: PNGSummaryExportAppearance = colorScheme == .dark ? .dark : .light
        let includeMap = PNGExportService.hasUsableRoute(workout)
        let configuration = PNGSummaryExportConfiguration(
            includeMap: includeMap,
            appearance: appearance,
            routeColorMode: routeMode
        )
        pngViewModel = PNGSummaryExportViewModel(
            workout: workout,
            segments: segments,
            initialConfiguration: configuration,
            announcementPolicy: announcementPolicy
        )
    }

    private func openVideoSheet() {
        guard canExportVideo else { return }
        let routeMode = WorkoutRouteColorMode(rawValue: storedRouteColorMode) ?? .solid
        let appearance: PNGSummaryExportAppearance = colorScheme == .dark ? .dark : .light
        let configuration = WorkoutVideoExportConfiguration(
            duration: .thirtySeconds,
            appearance: appearance,
            routeColorMode: routeMode
        )
        videoViewModel = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: configuration,
            analysisContext: analysisContext,
            announcementPolicy: announcementPolicy
        )
    }

    private func exportJSON() {
        do {
            let result = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: segments)
            saveFile(result)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func exportSplitsCSV() {
        do {
            let result = try exportService.exportSplitsCSV(workout: workout)
            saveFile(result)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func exportRecordedLapsCSV() {
        do {
            let result = try exportService.exportRecordedLapsCSV(workout: workout)
            saveFile(result)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func exportSegmentsCSV() {
        do {
            let result = try exportService.exportSegmentsCSV(segments: segments)
            saveFile(result)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func exportCombinedCSV() {
        do {
            let result = try exportService.exportCombinedCSV(workout: workout, segments: segments)
            saveFile(result)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func saveFile(_ result: ExportResult) {
        exportDocument = ExportFileDocument(data: result.data)
        exportContentType = result.format.contentType
        exportDefaultFilename = result.filename
        showingExporter = true
    }

    private func showError(_ message: String) {
        exportError = studioLocalized("Export failed: \(message). Try choosing a different location or format.")
        showingError = true
        announcementPolicy.handle(.exportFailed(message: message))
    }

    /// Takes the filename rather than the finished message, so the
    /// announcement names the file in every language.
    private func showSuccess(savedFilename filename: String, announce: Bool = true) {
        exportSuccess = studioLocalized("Saved to \(filename)")
        showingSuccess = true
        guard announce else { return }
        announcementPolicy.handle(.exportCompleted(name: filename))
    }
}

private struct VideoEligibilityKey: Hashable {
    let workoutID: UUID
    let routePointCount: Int
    let firstPointID: UUID?
    let lastPointID: UUID?
}

private struct VideoEligibilitySnapshot {
    let key: VideoEligibilityKey
    let assessment: WorkoutVideoExportEligibility.Assessment
}
