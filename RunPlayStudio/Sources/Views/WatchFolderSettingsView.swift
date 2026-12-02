import SwiftUI
import RunPlayCore
import AppKit

/// Watch-folder management (Settings pane): add/remove folders, pause,
/// import-existing-now, per-folder default tag, and the recent-imports list.
///
/// Everything is keyboard-navigable and VoiceOver-labelled; the folder table
/// rows expose their pause state and resolved meaning in the label so screen
/// readers get status without focus tricks.
struct WatchFolderSettingsView: View {
    @ObservedObject var coordinator: WatchFolderCoordinator

    @State private var newTagNameDraft: String = ""

    var body: some View {
        Form {
            foldersSection
            existingFilesSection
            recentImportsSection
            privacyFooter
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 560)
    }

    // MARK: - Folders

    private var foldersSection: some View {
        Section {
            if coordinator.folders.isEmpty {
                Text("No watched folders yet. Add one to import new GPX, TCX, FIT, and JSON files automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(coordinator.folders) { folder in
                    folderRow(folder)
                }
            }
        } header: {
            Text("Watched Folders")
        } footer: {
            VStack(alignment: .leading) {
                Text("Folders persist as security-scoped bookmarks and keep working across launches.")
                Text("Removing a folder does not remove imported workouts.")
            }
        }
    }

    private func folderRow(_ folder: WatchFolderConfiguration) -> some View {
        HStack {
            Image(systemName: statusIcon(for: folder))
                .foregroundStyle(statusColor(for: folder))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.displayName)
                    .fontWeight(.medium)
                if let path = folder.lastKnownPath {
                    Text(verbatim: Self.displayedLocation(path))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(statusText(for: folder))
                    .font(.caption)
                    .foregroundStyle(isUnavailable(folder) ? Color.orange : Color.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(spokenFolderStatus(for: folder))
            Spacer()
            DefaultTagField(folder: folder, coordinator: coordinator)
            Button {
                coordinator.setPaused(!folder.isPaused, folderID: folder.id)
            } label: {
                Text(coordinator.isEffectivelyPaused(folder) ? "Resume" : "Pause")
            }
            .disabled(coordinator.isPaused)
            .accessibilityLabel(coordinator.isEffectivelyPaused(folder)
                ? "Resume watching \(folder.displayName)"
                : "Pause watching \(folder.displayName)")
            Button(role: .destructive) {
                coordinator.removeFolder(id: folder.id)
            } label: {
                Text("Remove Folder")
            }
            .help(Text("Removing a folder does not remove imported workouts."))
            .accessibilityLabel(Self.removeFolderAccessibilityLabel(for: folder.displayName))
        }
        .padding(.vertical, 2)
    }

    /// Spoken name of a folder's removal button. The visible title stays
    /// "Remove Folder"; the spoken name tells VoiceOver users which of
    /// several watched folders the button removes.
    static func removeFolderAccessibilityLabel(for displayName: String, locale: Locale? = nil) -> String {
        studioLocalized("Remove \(displayName)", locale: locale)
    }

    // MARK: - Folder status

    /// A folder that was watchable but whose directory is currently gone
    /// (volume ejected, folder deleted or moved). A paused folder never reads
    /// as unavailable: pausing stops access on purpose, so an unreadable
    /// directory there is expected rather than a fault.
    private func isUnavailable(_ folder: WatchFolderConfiguration) -> Bool {
        !coordinator.isEffectivelyPaused(folder) && coordinator.unavailableFolderIDs.contains(folder.id)
    }

    private func statusText(for folder: WatchFolderConfiguration) -> String {
        Self.folderStatusText(
            masterPaused: coordinator.isPaused,
            folderPaused: folder.isPaused,
            unavailable: isUnavailable(folder)
        )
    }

    /// Row status words. Master pause comes first: while it is on, every row
    /// says so, because the folder's own pause choice is kept but not in force.
    /// The folder's own pause comes next, and a paused folder is never
    /// reported as unavailable.
    static func folderStatusText(
        masterPaused: Bool,
        folderPaused: Bool,
        unavailable: Bool,
        locale: Locale? = nil
    ) -> String {
        if masterPaused { return studioLocalized("Paused (all watching paused)", locale: locale) }
        if folderPaused { return studioLocalized("Paused", locale: locale) }
        if unavailable { return studioLocalized("Unavailable — watching resumes if it returns", locale: locale) }
        return studioLocalized("Watching", locale: locale)
    }

    private func statusIcon(for folder: WatchFolderConfiguration) -> String {
        if coordinator.isEffectivelyPaused(folder) { return "pause.circle" }
        if isUnavailable(folder) { return "exclamationmark.triangle" }
        return "arrow.down.circle"
    }

    private func statusColor(for folder: WatchFolderConfiguration) -> Color {
        if coordinator.isEffectivelyPaused(folder) { return Color.secondary }
        if isUnavailable(folder) { return Color.orange }
        return Color.green
    }

    /// Status spoken as text, because the icon is hidden from accessibility and
    /// colour alone must never be the only signal.
    private func spokenFolderStatus(for folder: WatchFolderConfiguration) -> String {
        Self.spokenFolderStatus(
            displayName: folder.displayName,
            status: statusText(for: folder),
            location: folder.lastKnownPath.map(Self.displayedLocation)
        )
    }

    /// The row's explicit accessibility label replaces what its children
    /// would say, so it must carry the location the row shows (#181: a moved
    /// folder shows where it is now). Without a known location it stays name
    /// and status.
    static func spokenFolderStatus(displayName: String, status: String, location: String?) -> String {
        guard let location else { return "\(displayName), \(status)" }
        return "\(displayName), \(status), \(location)"
    }

    /// The folder location as the row shows it: the home folder as a tilde.
    static func displayedLocation(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Existing files

    private var existingFilesSection: some View {
        Section {
            HStack {
                Button("Add Folder…") {
                    chooseFolder()
                }
                Button("Import Existing Files Now") {
                    coordinator.importExistingNow()
                }
                .disabled(!coordinator.canScanFolders)
                Spacer()
                Toggle("Pause Watching", isOn: Binding(
                    get: { coordinator.isPaused },
                    set: { coordinator.setAllPaused($0) }
                ))
                .accessibilityLabel("Pause watching all folders")
            }
        } header: {
            Text("Controls")
        } footer: {
            Text("Files still being written are detected by a size-stability check and imported once they settle. Each folder keeps a local content-hash ledger so nothing is imported twice.")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = studioLocalized("Choose a folder to watch for new workout files")
        panel.prompt = studioLocalized("Watch")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = coordinator.addFolder(url: url)
    }

    // MARK: - Recent imports

    private var recentImportsSection: some View {
        Section {
            if coordinator.recentImports.isEmpty {
                Text("Imports from watched folders will appear here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(coordinator.recentImports) { record in
                    RecentImportRow(record: record)
                }
            }
        } header: {
            Text("Recent Imports")
        }
    }

    // MARK: - Privacy

    private var privacyFooter: some View {
        Section {
            Text("Watched folders stay on this Mac. RunPlay Studio stores the folder bookmarks, a SHA-256 content hash and filename per processed file, and the outcome — nothing else, and nothing leaves the machine.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// One recent-import row: status icon, filename, folder, time, failure
/// detail, and reveal-in-Finder.
struct RecentImportRow: View {
    let record: WatchFolderImportRecord
    @State private var revealFailed = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.fileName)
                    .fontWeight(.medium)
                HStack(spacing: 4) {
                    Text(record.folderName)
                    Text("·")
                    Text(record.processedAt, style: .time)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !record.failureDetail.isEmpty {
                    Text(record.failureDetail)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                if let detail = record.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            // The status icon is hidden from accessibility, so the spoken row
            // must carry the status as text — never colour or icon alone.
            .accessibilityElement(children: .combine)
            .accessibilityLabel(spokenSummary)
            Spacer()
            Button {
                reveal()
            } label: {
                Label("Reveal", systemImage: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show this file in Finder")
            .accessibilityLabel("Reveal \(record.fileName) in Finder")
        }
        .padding(.vertical, 2)
    }

    private var iconName: String {
        switch record.status {
        case .imported: return "checkmark.circle.fill"
        case .skippedDuplicate: return "arrow.uturn.right.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .awaitingReview: return "questionmark.circle"
        }
    }

    private var iconColor: Color {
        switch record.status {
        case .imported: return .green
        case .skippedDuplicate: return .secondary
        case .failed: return .red
        case .awaitingReview: return .orange
        }
    }

    /// Spoken form of the row: status as text, then file, folder, time, and
    /// any failure detail. Deliberately excludes the icon and colour.
    private var spokenSummary: String {
        var parts = [statusText, record.fileName, record.folderName]
        if !record.failureDetail.isEmpty {
            parts.append(record.failureDetail)
        }
        if let detail = record.detail {
            parts.append(detail)
        }
        return parts.joined(separator: ", ")
    }

    private var statusText: String {
        switch record.status {
        case .imported: return studioLocalized("Imported")
        case .skippedDuplicate: return studioLocalized("Skipped, already imported")
        case .failed: return studioLocalized("Failed")
        case .awaitingReview: return studioLocalized("Waiting for review")
        }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([record.fileURL])
    }
}


/// The default-tag field of one folder row. Edits are staged and committed on
/// Return or when the field loses focus; Escape discards them (#183).
private struct DefaultTagField: View {
    let folder: WatchFolderConfiguration
    @ObservedObject var coordinator: WatchFolderCoordinator
    @State private var draft: DefaultTagDraft
    @FocusState private var focused: Bool

    init(folder: WatchFolderConfiguration, coordinator: WatchFolderCoordinator) {
        self.folder = folder
        self.coordinator = coordinator
        _draft = State(initialValue: DefaultTagDraft(committed: folder.defaultTagName))
    }

    var body: some View {
        TextField("Default tag", text: $draft.text)
            .textFieldStyle(.roundedBorder)
            .frame(width: 130)
            .focused($focused)
            .onSubmit { commit() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onChange(of: folder.defaultTagName) { _, stored in
                draft.committedExternally(stored)
            }
            .onExitCommand {
                draft.discard()
                focused = false
            }
            .help("Tag applied to workouts imported from this folder. Leave empty for none.")
            .accessibilityLabel("Default tag for \(folder.displayName)")
    }

    private func commit() {
        if let value = draft.commit() {
            coordinator.setDefaultTag(value, folderID: folder.id)
        }
    }
}
