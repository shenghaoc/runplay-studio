import RunPlayCore
import SwiftUI

extension Notification.Name {
    static let runPlayWorkspaceCommand = Notification.Name("runplay.workspace-command")
}

private struct WorkoutTabSelectionKey: FocusedValueKey {
    typealias Value = Binding<WorkoutDetailView.ViewTab>
}

extension FocusedValues {
    var workoutTabSelection: Binding<WorkoutDetailView.ViewTab>? {
        get { self[WorkoutTabSelectionKey.self] }
        set { self[WorkoutTabSelectionKey.self] = newValue }
    }
}

/// Actions for top-level workspace navigation from the menu bar.
struct AppWorkspaceActions {
    var showPersonalHeatmap: () -> Void
    var showTrends: () -> Void
    var showPersonalRecords: () -> Void
    var showRouteGroups: () -> Void = {}
    var showAllRuns: () -> Void = {}
    var importFile: () -> Void = {}
    var importStravaArchive: () -> Void = {}
    var importAppleHealthExport: () -> Void = {}
}

private struct AppWorkspaceActionsKey: FocusedValueKey {
    typealias Value = AppWorkspaceActions
}

extension FocusedValues {
    var appWorkspaceActions: AppWorkspaceActions? {
        get { self[AppWorkspaceActionsKey.self] }
        set { self[AppWorkspaceActionsKey.self] = newValue }
    }
}

/// Window-wide navigation and replay commands exposed through the native menu bar.
///
/// Titles and help come from `CommandRegistry`, which also lists each shortcut
/// for Help ▸ Keyboard Shortcuts, so a shortcut set here must match its entry
/// there. Handlers use focused action bundles so availability follows the
/// active workspace. A narrow NotificationCenter fallback remains for workspace
/// navigation when macOS clears scene focus (for example after reopening the singleton window).
struct WorkoutViewCommands: Commands {
    @FocusedBinding(\.workoutTabSelection) private var selectedTab
    @FocusedValue(\.appWorkspaceActions) private var workspaceActions
    @FocusedValue(\.replayActions) private var replayActions
    @FocusedValue(\.elevationActions) private var elevationActions
    @FocusedValue(\.libraryActions) private var libraryActions
    @FocusedValue(\.mapActions) private var mapActions
    @AppStorage(RouteMapStyleChoice.storageKey) private var mapStyleRaw = RouteMapStyleChoice.standard.rawValue
    @FocusedValue(\.exportActions) private var exportActions
    @FocusedValue(\.appPresentationActions) private var presentationActions
    @FocusedValue(\.sheetPresentationActive) private var sheetActive

    private var isSheetBlocking: Bool { sheetActive == true }

    private var replayAvailable: Bool {
        !isSheetBlocking && (replayActions?.isAvailable() ?? false)
    }

    private var libraryAvailable: Bool {
        !isSheetBlocking && (libraryActions?.isAvailable() ?? false)
    }

    private var mapAvailable: Bool {
        !isSheetBlocking && (mapActions?.isAvailable() ?? false)
    }

    private var exportAvailable: Bool {
        !isSheetBlocking && exportActions != nil
    }

    private var routeColorAvailable: Bool {
        mapAvailable && (mapActions?.supportsRouteColor() ?? false)
    }

    /// Runs a workspace command through the focused scene's actions, or
    /// posts it for the workspace when no scene has focus.
    private func performWorkspaceCommand(
        _ command: AppWorkspaceCommand, _ action: (AppWorkspaceActions) -> Void
    ) {
        if let workspaceActions {
            action(workspaceActions)
        } else {
            NotificationCenter.default.post(
                name: .runPlayWorkspaceCommand,
                object: command
            )
        }
    }

    var body: some Commands {
        // `importExport` is absent from a non-document SwiftUI app's File menu,
        // so place these actions after the always-present New item instead.
        CommandGroup(after: .newItem) {
            Button(CommandRegistry.definition(for: .importFile).menuTitle) {
                workspaceActions?.importFile()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .importStravaArchive).menuTitle) {
                workspaceActions?.importStravaArchive()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .importStravaArchive).purpose)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .importAppleHealthExport).menuTitle) {
                workspaceActions?.importAppleHealthExport()
            }
            .help(CommandRegistry.definition(for: .importAppleHealthExport).purpose)
            .disabled(isSheetBlocking)

            Divider()

            // Mirrors the toolbar Export pull-down, which Tab does not reach
            // while Full Keyboard Access is off (the macOS default).
            Menu("Export") {
                exportButton(.exportSummaryJSON) { $0.exportSummaryJSON() }
                exportButton(.exportDistanceSplitsCSV) { $0.exportDistanceSplitsCSV() }
                exportButton(
                    .exportRecordedLapsCSV,
                    isEnabled: exportActions?.canExportRecordedLaps() ?? false
                ) { $0.exportRecordedLapsCSV() }
                exportButton(.exportSegmentsCSV) { $0.exportSegmentsCSV() }

                Divider()

                exportButton(.exportSummaryCardPNG) { $0.exportSummaryCardPNG() }
                exportButton(
                    .exportRouteReplayMP4,
                    isEnabled: exportActions?.canExportRouteReplay() ?? false
                ) { $0.exportRouteReplayMP4() }

                Divider()

                exportButton(.exportAllCSV) { $0.exportAllCSV() }
            }
            .disabled(!exportAvailable)
        }

        CommandMenu("Workout") {
            Button(CommandRegistry.definition(for: .workoutOverview).menuTitle) {
                selectedTab = .overview
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(selectedTab == nil || isSheetBlocking)

            Button(CommandRegistry.definition(for: .workoutCharts).menuTitle) {
                selectedTab = .charts
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(selectedTab == nil || isSheetBlocking)

            Button(CommandRegistry.definition(for: .workoutSplits).menuTitle) {
                selectedTab = .splits
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(selectedTab == nil || isSheetBlocking)

            Button(CommandRegistry.definition(for: .workoutSegments).menuTitle) {
                selectedTab = .segments
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(selectedTab == nil || isSheetBlocking)

            Divider()

            Button(CommandRegistry.definition(for: .correctElevation).menuTitle) {
                elevationActions?.correct()
            }
            .help(CommandRegistry.definition(for: .correctElevation).purpose)
            .disabled(isSheetBlocking || !(elevationActions?.canCorrect() ?? false))

            Toggle(
                CommandRegistry.definition(for: .useRecordedElevation).menuTitle,
                isOn: Binding(
                    get: { elevationActions?.usesRecordedElevation() ?? false },
                    set: { elevationActions?.setUsesRecordedElevation($0) }
                )
            )
            .help(CommandRegistry.definition(for: .useRecordedElevation).purpose)
            .disabled(isSheetBlocking || !(elevationActions?.canChooseRecorded() ?? false))
        }

        CommandMenu("Replay") {
            Button(CommandRegistry.definition(for: .replayPlayPause).menuTitle) {
                replayActions?.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .help(CommandRegistry.definition(for: .replayPlayPause).purpose)
            .disabled(!replayAvailable)

            Button(CommandRegistry.definition(for: .replaySeekBackward).menuTitle) {
                replayActions?.seekBackward()
            }
            .keyboardShortcut(.leftArrow, modifiers: .option)
            .disabled(!replayAvailable)

            Button(CommandRegistry.definition(for: .replaySeekForward).menuTitle) {
                replayActions?.seekForward()
            }
            .keyboardShortcut(.rightArrow, modifiers: .option)
            .disabled(!replayAvailable)

            Button(CommandRegistry.definition(for: .replaySlower).menuTitle) {
                replayActions?.slower()
            }
            .keyboardShortcut("[", modifiers: [])
            .disabled(!replayAvailable)

            Button(CommandRegistry.definition(for: .replayFaster).menuTitle) {
                replayActions?.faster()
            }
            .keyboardShortcut("]", modifiers: [])
            .disabled(!replayAvailable)

            Divider()

            Button(CommandRegistry.definition(for: .replayRestart).menuTitle) {
                replayActions?.restart()
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            .disabled(!replayAvailable)
        }

        CommandMenu("Library") {
            Button(CommandRegistry.definition(for: .showAllRuns).menuTitle) {
                performWorkspaceCommand(.showAllRuns) { $0.showAllRuns() }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .showAllRuns).purpose)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .showPersonalHeatmap).menuTitle) {
                performWorkspaceCommand(.showPersonalHeatmap) { $0.showPersonalHeatmap() }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .showPersonalHeatmap).purpose)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .showTrends).menuTitle) {
                performWorkspaceCommand(.showTrends) { $0.showTrends() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .showTrends).purpose)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .showPersonalRecords).menuTitle) {
                performWorkspaceCommand(.showPersonalRecords) { $0.showPersonalRecords() }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .showPersonalRecords).purpose)
            .disabled(isSheetBlocking)

            Button(CommandRegistry.definition(for: .showRouteGroups).menuTitle) {
                performWorkspaceCommand(.showRouteGroups) { $0.showRouteGroups() }
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .showRouteGroups).purpose)
            .disabled(isSheetBlocking)

            Divider()

            Button(CommandRegistry.definition(for: .focusLibrarySearch).menuTitle) {
                libraryActions?.focusSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .help(CommandRegistry.definition(for: .focusLibrarySearch).purpose)
            .disabled(!libraryAvailable)

            Button(CommandRegistry.definition(for: .editSelectedTags).menuTitle) {
                libraryActions?.editTags()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .help(CommandRegistry.definition(for: .editSelectedTags).purpose)
            .disabled(
                !libraryAvailable
                    || !(libraryActions?.canEditTags() ?? false)
            )
        }

        // A `CommandMenu("View")` would add a second View menu beside the
        // standard one; the map commands go at the top of the standard menu.
        CommandGroup(before: .toolbar) {
            Button(CommandRegistry.definition(for: .mapFit).menuTitle) {
                mapActions?.fit()
            }
            .keyboardShortcut("0", modifiers: .command)
            .help(CommandRegistry.definition(for: .mapFit).purpose)
            .disabled(!mapAvailable)

            Button(CommandRegistry.definition(for: .mapTogglePresentation).menuTitle) {
                mapActions?.togglePresentation()
            }
            .help(CommandRegistry.definition(for: .mapTogglePresentation).purpose)
            .disabled(!mapAvailable || !(mapActions?.canTogglePresentation() ?? false))

            Toggle(CommandRegistry.definition(for: .mapFollowRunner).menuTitle, isOn: Binding(
                get: { mapActions?.isFollowingRunner() ?? false },
                set: { mapActions?.setFollowingRunner($0) }
            ))
            .help(CommandRegistry.definition(for: .mapFollowRunner).purpose)
            .disabled(!mapAvailable || !(mapActions?.canFollowRunner() ?? false))

            Button(CommandRegistry.definition(for: .mapOpenInMaps).menuTitle) {
                mapActions?.openInMaps()
            }
            .help(CommandRegistry.definition(for: .mapOpenInMaps).purpose)
            .disabled(!mapAvailable || !(mapActions?.canOpenInMaps() ?? false))

            Menu {
                ForEach(RouteMapStyleChoice.allCases, id: \.self) { style in
                    Toggle(style.displayName, isOn: Binding(
                        get: { mapStyleRaw == style.rawValue },
                        set: { isOn in
                            if isOn { mapStyleRaw = style.rawValue }
                        }
                    ))
                    .help(CommandRegistry.definition(for: CommandRegistry.mapStyleCommand(for: style)).purpose)
                }
            } label: {
                Text(studioLocalized("Map Style"))
                Text((RouteMapStyleChoice(rawValue: mapStyleRaw) ?? .standard).displayName)
            }
            .disabled(!mapAvailable)

            Divider()

            // Mirrors the map's Route Color pull-down, which Tab does not reach
            // while Full Keyboard Access is off (the macOS default).
            Menu {
                ForEach(WorkoutRouteColorMode.allCases, id: \.self) { mode in
                    let command = CommandRegistry.definition(
                        for: CommandRegistry.routeColorCommand(for: mode)
                    )
                    Toggle(mode.displayName, isOn: Binding(
                        get: { mapActions?.routeColorMode() == mode },
                        set: { isOn in
                            if isOn { mapActions?.selectRouteColor(mode) }
                        }
                    ))
                    .keyboardShortcut(command.menuKeyboardShortcut)
                    .help(command.purpose)
                    .disabled(
                        !routeColorAvailable
                            || !(mapActions?.canSelectRouteColor(mode) ?? false)
                    )
                }
            } label: {
                Text(studioLocalized("Route Color"))
                if let mode = mapActions?.routeColorMode() {
                    Text(mode.displayName)
                }
            }
            .disabled(!routeColorAvailable)

            Divider()
        }

        CommandGroup(replacing: .help) {
            Button(CommandRegistry.definition(for: .keyboardShortcutsHelp).menuTitle) {
                presentationActions?.showKeyboardShortcuts()
            }
            .keyboardShortcut("/", modifiers: .command)
            .help(CommandRegistry.definition(for: .keyboardShortcutsHelp).purpose)
        }
    }

    private func exportButton(
        _ id: CommandID,
        isEnabled: Bool = true,
        perform: @escaping (ExportActions) -> Void
    ) -> some View {
        let command = CommandRegistry.definition(for: id)
        return Button(command.menuTitle) {
            if let exportActions { perform(exportActions) }
        }
        .keyboardShortcut(command.menuKeyboardShortcut)
        .help(command.purpose)
        .disabled(!exportAvailable || !isEnabled)
    }
}
