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
/// Each title, shortcut and help text is written at its button; the menu bar
/// is the list of shortcuts. Handlers use focused action bundles so
/// availability follows the active workspace. A narrow NotificationCenter fallback remains for workspace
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
            Button("Import File…") {
                workspaceActions?.importFile()
            }
            .keyboardShortcut("i", modifiers: .command)
            .help("Import a GPX, TCX, FIT, or JSON workout file")
            .disabled(isSheetBlocking)

            Button("Import Strava Archive…") {
                workspaceActions?.importStravaArchive()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .help("Import running activities from a local Strava bulk-export ZIP")
            .disabled(isSheetBlocking)

            Button("Import Apple Health Export…") {
                workspaceActions?.importAppleHealthExport()
            }
            .help("Review and import workouts from a local Apple Health export.zip")
            .disabled(isSheetBlocking)

            Divider()

            // Mirrors the toolbar Export pull-down, which Tab does not reach
            // while Full Keyboard Access is off (the macOS default).
            Menu("Export") {
                Button("Summary (JSON)…") { exportActions?.exportSummaryJSON() }
                    .help("Export the workout summary as JSON")
                    .disabled(!exportAvailable)
                Button("Distance Splits (CSV)…") { exportActions?.exportDistanceSplitsCSV() }
                    .help("Export calculated kilometer splits as CSV")
                    .disabled(!exportAvailable)
                Button("Recorded Laps (CSV)…") { exportActions?.exportRecordedLapsCSV() }
                    .help("Export source-recorded laps as CSV. Disabled when the workout has no recorded laps.")
                    .disabled(!exportAvailable || !(exportActions?.canExportRecordedLaps() ?? false))
                Button("Segments (CSV)…") { exportActions?.exportSegmentsCSV() }
                    .help("Export detected segments as CSV")
                    .disabled(!exportAvailable)

                Divider()

                Button("Summary Card (PNG)…") { exportActions?.exportSummaryCardPNG() }
                    .keyboardShortcut("e", modifiers: .command)
                    .help("Open options for exporting the workout summary card as a PNG image")
                    .disabled(!exportAvailable)
                Button("Route Replay (MP4)…") { exportActions?.exportRouteReplayMP4() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .help("Open options for exporting the route replay as an MP4 video. Disabled when the workout cannot be exported as video.")
                    .disabled(!exportAvailable || !(exportActions?.canExportRouteReplay() ?? false))

                Divider()

                Button("All (CSV)…") { exportActions?.exportAllCSV() }
                    .help("Export distance splits, recorded laps, and segments as one combined CSV")
                    .disabled(!exportAvailable)
            }
            .disabled(!exportAvailable)
        }

        CommandMenu("Workout") {
            Button("Overview") {
                selectedTab = .overview
            }
            .keyboardShortcut("1", modifiers: .command)
            .help("Show the workout overview and map")
            .disabled(selectedTab == nil || isSheetBlocking)

            Button("Charts") {
                selectedTab = .charts
            }
            .keyboardShortcut("2", modifiers: .command)
            .help("Show metric charts")
            .disabled(selectedTab == nil || isSheetBlocking)

            Button("Splits") {
                selectedTab = .splits
            }
            .keyboardShortcut("3", modifiers: .command)
            .help("Show distance splits and recorded laps")
            .disabled(selectedTab == nil || isSheetBlocking)

            Button("Segments") {
                selectedTab = .segments
            }
            .keyboardShortcut("4", modifiers: .command)
            .help("Show detected segment highlights")
            .disabled(selectedTab == nil || isSheetBlocking)

            Divider()

            Button("Correct Elevation") {
                elevationActions?.correct()
            }
            .help("Correct this run's elevation from the DEM tile folder again, for example after adding tiles")
            .disabled(isSheetBlocking || !(elevationActions?.canCorrect() ?? false))

            Toggle(
                "Use Recorded Elevation",
                isOn: Binding(
                    get: { elevationActions?.usesRecordedElevation() ?? false },
                    set: { elevationActions?.setUsesRecordedElevation($0) }
                )
            )
            .help("Keep this run's recorded altitude instead of DEM elevation")
            .disabled(isSheetBlocking || !(elevationActions?.canChooseRecorded() ?? false))
        }

        CommandMenu("Replay") {
            Button("Play/Pause") {
                replayActions?.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .help("Toggle route replay. Disabled while editing text.")
            .disabled(!replayAvailable)

            Button("Seek Backward 5 Seconds") {
                replayActions?.seekBackward()
            }
            .keyboardShortcut(.leftArrow, modifiers: .option)
            .help("Seek replay backward by five elapsed seconds")
            .disabled(!replayAvailable)

            Button("Seek Forward 5 Seconds") {
                replayActions?.seekForward()
            }
            .keyboardShortcut(.rightArrow, modifiers: .option)
            .help("Seek replay forward by five elapsed seconds")
            .disabled(!replayAvailable)

            Button("Slower") {
                replayActions?.slower()
            }
            .keyboardShortcut("[", modifiers: [])
            .help("Choose the previous slower supported playback speed")
            .disabled(!replayAvailable)

            Button("Faster") {
                replayActions?.faster()
            }
            .keyboardShortcut("]", modifiers: [])
            .help("Choose the next faster supported playback speed")
            .disabled(!replayAvailable)

            Divider()

            Button("Restart") {
                replayActions?.restart()
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
            .help("Restart replay from the beginning and pause")
            .disabled(!replayAvailable)
        }

        CommandMenu("Library") {
            Button("All Runs") {
                performWorkspaceCommand(.showAllRuns) { $0.showAllRuns() }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .help("Browse and search the full local workout library")
            .disabled(isSheetBlocking)

            Button("Personal Heatmap") {
                performWorkspaceCommand(.showPersonalHeatmap) { $0.showPersonalHeatmap() }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .help("Show personal route heatmap across the local library")
            .disabled(isSheetBlocking)

            Button("Trends") {
                performWorkspaceCommand(.showTrends) { $0.showTrends() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("Analyse the whole workout library over time by week, month, or year")
            .disabled(isSheetBlocking)

            Button("Records") {
                performWorkspaceCommand(.showPersonalRecords) { $0.showPersonalRecords() }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .help("Show personal records across the local workout library")
            .disabled(isSheetBlocking)

            Button("Routes") {
                performWorkspaceCommand(.showRouteGroups) { $0.showRouteGroups() }
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .help("Group runs that follow the same route and show pace progression on each")
            .disabled(isSheetBlocking)

            Divider()

            Button("Find in All Runs") {
                libraryActions?.focusSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("Focus the All Runs search field")
            .disabled(!libraryAvailable)

            Button("Edit Tags…") {
                libraryActions?.editTags()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .help("Edit tags for the selected library workout(s)")
            .disabled(
                !libraryAvailable
                    || !(libraryActions?.canEditTags() ?? false)
            )
        }

        // A `CommandMenu("View")` would add a second View menu beside the
        // standard one; the map commands go at the top of the standard menu.
        CommandGroup(before: .toolbar) {
            Button("Fit Map") {
                mapActions?.fit()
            }
            .keyboardShortcut("0", modifiers: .command)
            .help("Fit the visible route, comparison routes, or heatmap")
            .disabled(!mapAvailable)

            Button("Toggle 2D/3D") {
                mapActions?.togglePresentation()
            }
            .help("Toggle the visible map between 2D and 3D presentation")
            .disabled(!mapAvailable || !(mapActions?.canTogglePresentation() ?? false))

            Toggle("Follow Runner", isOn: Binding(
                get: { mapActions?.isFollowingRunner() ?? false },
                set: { mapActions?.setFollowingRunner($0) }
            ))
            .help("Keep the map on the runner during replay")
            .disabled(!mapAvailable || !(mapActions?.canFollowRunner() ?? false))

            Button("Open in Maps") {
                mapActions?.openInMaps()
            }
            .help("Opens the replay position in Apple Maps. This hands the location of that point to Apple Maps.")
            .disabled(!mapAvailable || !(mapActions?.canOpenInMaps() ?? false))

            Menu {
                Toggle(RouteMapStyleChoice.standard.displayName, isOn: Binding(
                    get: { mapStyleRaw == RouteMapStyleChoice.standard.rawValue },
                    set: { if $0 { mapStyleRaw = RouteMapStyleChoice.standard.rawValue } }
                ))
                .help("Show route maps as a standard map")
                Toggle(RouteMapStyleChoice.satellite.displayName, isOn: Binding(
                    get: { mapStyleRaw == RouteMapStyleChoice.satellite.rawValue },
                    set: { if $0 { mapStyleRaw = RouteMapStyleChoice.satellite.rawValue } }
                ))
                .help("Show route maps as satellite imagery")
                Toggle(RouteMapStyleChoice.hybrid.displayName, isOn: Binding(
                    get: { mapStyleRaw == RouteMapStyleChoice.hybrid.rawValue },
                    set: { if $0 { mapStyleRaw = RouteMapStyleChoice.hybrid.rawValue } }
                ))
                .help("Show route maps as satellite imagery with roads and labels")
            } label: {
                Text(studioLocalized("Map Style"))
                Text((RouteMapStyleChoice(rawValue: mapStyleRaw) ?? .standard).displayName)
            }
            .disabled(!mapAvailable)

            Divider()

            // Mirrors the map's Route Color pull-down, which Tab does not reach
            // while Full Keyboard Access is off (the macOS default).
            Menu {
                Toggle(WorkoutRouteColorMode.solid.displayName, isOn: Binding(
                    get: { mapActions?.routeColorMode() == .solid },
                    set: { if $0 { mapActions?.selectRouteColor(.solid) } }
                ))
                .keyboardShortcut("0", modifiers: [.command, .option])
                .help("Show the workout route in the primary color")
                .disabled(!routeColorAvailable || !(mapActions?.canSelectRouteColor(.solid) ?? false))
                Toggle(WorkoutRouteColorMode.pace.displayName, isOn: Binding(
                    get: { mapActions?.routeColorMode() == .pace },
                    set: { if $0 { mapActions?.selectRouteColor(.pace) } }
                ))
                .keyboardShortcut("1", modifiers: [.command, .option])
                .help("Color the workout route by relative pace. Disabled when pace coloring is unavailable.")
                .disabled(!routeColorAvailable || !(mapActions?.canSelectRouteColor(.pace) ?? false))
                Toggle(WorkoutRouteColorMode.heartRate.displayName, isOn: Binding(
                    get: { mapActions?.routeColorMode() == .heartRate },
                    set: { if $0 { mapActions?.selectRouteColor(.heartRate) } }
                ))
                .keyboardShortcut("2", modifiers: [.command, .option])
                .help("Color the workout route by relative heart rate. Disabled when heart-rate coloring is unavailable.")
                .disabled(!routeColorAvailable || !(mapActions?.canSelectRouteColor(.heartRate) ?? false))
                Toggle(WorkoutRouteColorMode.power.displayName, isOn: Binding(
                    get: { mapActions?.routeColorMode() == .power },
                    set: { if $0 { mapActions?.selectRouteColor(.power) } }
                ))
                .keyboardShortcut("3", modifiers: [.command, .option])
                .help("Color the workout route by relative running power. Disabled when power coloring is unavailable.")
                .disabled(!routeColorAvailable || !(mapActions?.canSelectRouteColor(.power) ?? false))
                Toggle(WorkoutRouteColorMode.correctedElevation.displayName, isOn: Binding(
                    get: { mapActions?.routeColorMode() == .correctedElevation },
                    set: { if $0 { mapActions?.selectRouteColor(.correctedElevation) } }
                ))
                .keyboardShortcut("4", modifiers: [.command, .option])
                .help("Color the workout route by corrected elevation. Disabled when elevation coloring is unavailable.")
                .disabled(!routeColorAvailable || !(mapActions?.canSelectRouteColor(.correctedElevation) ?? false))
            } label: {
                Text(studioLocalized("Route Color"))
                if let mode = mapActions?.routeColorMode() {
                    Text(mode.displayName)
                }
            }
            .disabled(!routeColorAvailable)

            Divider()
        }

        // The app has no help book, so the Help menu keeps only its search field.
        CommandGroup(replacing: .help) {}
    }
}
