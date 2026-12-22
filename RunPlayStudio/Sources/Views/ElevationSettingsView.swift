import SwiftUI
import RunPlayCore
import UniformTypeIdentifiers

/// Elevation settings (Settings pane): the DEM tile folder the user
/// downloaded, whether new imports are corrected, and the explicit pass over
/// the existing library. Keyboard-navigable; every status is text, never
/// colour alone.
struct ElevationSettingsView: View {
    /// Observed for the library the uncorrected-run count reads, and told
    /// while the folder panel is open.
    @Bindable var appState: AppState
    var elevation: ElevationCorrectionModel
    @State private var folderMessage: String?

    var body: some View {
        Form {
            folderSection
            importSection
            librarySection
            privacyFooter
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 520)
        .fileImporter(
            isPresented: $appState.showDEMFolderImporter,
            allowedContentTypes: [.folder]
        ) { result in
            switch result {
            case .success(let url):
                folderMessage = elevation.chooseDEMTileFolder(at: url)
            case .failure(let error):
                guard !isUserFilePanelCancellation(error) else { return }
                folderMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Folder

    private var folderSection: some View {
        Section {
            if let folder = elevation.demTileSettings.folder {
                LabeledContent("Folder", value: folder.displayName)
                if case .unavailable(let message) = elevation.demFolderStatus {
                    Text(message)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.orange)
                }
                Picker("Zoom", selection: zoomBinding(for: folder)) {
                    ForEach(folder.availableZooms, id: \.self) { zoom in
                        Text("\(zoom)").tag(zoom)
                    }
                }
                .disabled(elevation.demFolderStatus != .ready || passIsRunning)
                .help("Higher zooms hold finer detail but need more tiles per run")
                LabeledContent("Tile size", value: studioLocalized("\(folder.tileSize) pixels"))
            } else {
                Text("No tile folder chosen. Runs keep their recorded elevation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(elevation.demTileSettings.folder == nil ? "Choose Folder…" : "Choose Another Folder…") {
                    appState.showDEMFolderImporter = true
                }
                .disabled(passIsRunning)
                if elevation.demTileSettings.folder != nil {
                    Button("Stop Using Folder") {
                        folderMessage = nil
                        elevation.forgetDEMTileFolder()
                    }
                    .disabled(passIsRunning)
                }
            }
            if let folderMessage {
                Text(folderMessage)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("DEM tile folder")
        } footer: {
            Text("A folder of Terrarium PNG elevation tiles in z/x/y.png layout that you downloaded yourself, such as the free AWS Terrain Tiles. RunPlay Studio only reads it and never downloads tiles. Zoom 13 or 14 suits running.")
        }
    }

    private func zoomBinding(for folder: DEMTileFolder) -> Binding<Int> {
        Binding(
            get: { elevation.demTileSettings.folder?.zoom ?? folder.zoom },
            set: { folderMessage = elevation.setDEMTileZoom($0) }
        )
    }

    // MARK: - New imports

    private var importSection: some View {
        Section {
            Toggle("Correct new imports", isOn: Binding(
                get: { elevation.demTileSettings.correctsNewImports },
                set: { elevation.setDEMCorrectsNewImports($0) }
            ))
            .disabled(elevation.demTileSettings.folder == nil)
        } header: {
            Text("Imports")
        } footer: {
            Text("Altitude from a watch that records a barometric altimeter is kept, and DEM elevation fills its gaps. Other recorded altitude is replaced wherever a tile covers the route. Choose Workout ▸ Use Recorded Elevation to undo it for one run.")
        }
    }

    // MARK: - Library

    private var passIsRunning: Bool {
        if case .running = elevation.demCorrectionPassState { return true }
        return false
    }

    private var librarySection: some View {
        Section {
            switch elevation.demCorrectionPassState {
            case .idle, .finished:
                let uncorrected = elevation.demUncorrectedCount
                Button(uncorrected > 0
                    ? "Correct Elevation of \(uncorrected) Runs"
                    : "Correct Library Elevation") {
                    elevation.correctLibraryElevation()
                }
                .disabled(elevation.demFolderStatus != .ready || !appState.hasPersistedLibrary)
                if case .finished(let summary) = elevation.demCorrectionPassState {
                    Text(summary)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                }
            case .running(let completed, let total, let name):
                VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
                    ProgressView(value: total > 0 ? Double(completed) / Double(total) : 0) {
                        Text(name.isEmpty
                            ? studioLocalized("Correcting — \(completed) of \(total) runs")
                            : studioLocalized("Correcting — \(completed) of \(total) runs — \(name)"))
                            .font(AppDesign.Typography.compactLabel)
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel") {
                        elevation.cancelDEMCorrectionPass()
                    }
                }
            }
        } header: {
            Text("Library")
        } footer: {
            Text("Corrects runs already in your library. Runs that were only partly covered are checked again, in case you have added tiles. Cancelling keeps every run corrected so far.")
        }
    }

    private var privacyFooter: some View {
        Section {
            Text("The folder is remembered as a bookmark beside your workout library on this Mac. Tiles never leave it, and nothing is uploaded.")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
        }
    }
}
