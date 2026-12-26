import Foundation
import SwiftUI
import RunPlayCore
import UniformTypeIdentifiers

/// Manages security-scoped resource access for the lifetime of an async import.
///
/// On macOS, files selected via `.fileImporter` may require
/// `startAccessingSecurityScopedResource()` to remain accessible. This wrapper
/// keeps access alive until deallocation, which occurs after the async import
/// task completes and the URL is no longer needed.
private final class SecurityScopedURL: Sendable {
    let url: URL
    private let isAccessing: Bool

    init(_ url: URL) {
        self.url = url
        self.isAccessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessing {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Supported import file types.
/// Generic data keeps custom .tcx/.fit files selectable; importer validation
/// still rejects unsupported extensions with a clear error.
extension UTType {
    static let supportedImportTypes: [UTType] = [.data]
    static let stravaArchiveTypes: [UTType] = [.zip]
    /// An Apple Health export is delivered as the same container shape.
    static let appleHealthExportTypes: [UTType] = [.zip]
}

private extension View {
    /// Imports files dropped on the view.
    ///
    /// Each column of the split view takes drops itself. A drop destination
    /// around the whole split view makes the sidebar's list lay out forever.
    func opensDroppedFiles(with imports: WorkoutImportModel) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            imports.openFiles(urls)
        }
    }
}

/// The main window's content: the sidebar and the workspace it selects.
struct ContentView: View {
    @Bindable var appState: AppState
    /// The sidebar lists smart collections and favourites.
    private let organization: LibraryOrganizationModel
    /// The import sheets and their progress.
    private let imports: WorkoutImportModel
    /// The selected workout and workout-detail tab are per-window scene state.
    @SceneStorage("runplay.selectedWorkoutID") private var storedSelectedWorkoutID = ""
    @SceneStorage("runplay.workoutDetailTab") private var storedWorkoutDetailTabRaw = "Overview"
    @Environment(\.scenePhase) private var scenePhase
    /// The window's undo manager, which Edit > Undo and Redo use.
    @Environment(\.undoManager) private var undoManager
    /// Sidebar visibility is an application preference.
    @AppStorage("runplay.sidebarVisibility") private var storedSidebarVisibilityRaw = "automatic"
    /// The All Runs inspector, which `WorkoutLibraryView` opens and closes.
    @SceneStorage(WorkoutLibraryView.inspectorStorageKey) private var showsLibraryInspector = false
    @State private var isWindowNarrow = false
    @State private var sidebarSelection: SidebarSelection?
    @State private var showKeyboardShortcuts = false
    @State private var descendantPresentationActive = false
    @State private var exportCommandRelay = ExportCommandRelay()
    /// The visible map's actions, for the Fit Map toolbar item.
    @FocusedValue(\.mapActions) private var mapActions

    init(appState: AppState) {
        _appState = Bindable(wrappedValue: appState)
        self.organization = appState.libraryOrganization
        self.imports = appState.imports
        self._sidebarSelection = State(initialValue: appState.navigation.sidebarSelection)
    }

    private var isSheetPresented: Bool {
        appState.isModalPresentationActive
            || showKeyboardShortcuts
            || descendantPresentationActive
    }

    /// Library root of this launch: the default folder in Application Support
    /// unless the environment overrides it.
    static var defaultLibraryRoot: URL {
        libraryRoot(environment: ProcessInfo.processInfo.environment)
    }

    /// Library root for one environment. The default is `RunPlayStudio` in
    /// Application Support, or `RunPlayStudio-Debug` in a Debug build, so a
    /// Debug app never opens the Release app's library by itself.
    /// `RUNPLAY_LIBRARY_ROOT` overrides both.
    ///
    /// Manual GUI checks need a throwaway library, and `HOME` cannot provide
    /// one: Application Support resolves through the OS rather than the
    /// environment, so a Release test launch otherwise opens the real
    /// library. The override is opt in and absent from normal launches.
    static func libraryRoot(environment: [String: String]) -> URL {
        if let override = environment["RUNPLAY_LIBRARY_ROOT"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        #if DEBUG
        let folder = "RunPlayStudio-Debug"
        #else
        let folder = "RunPlayStudio"
        #endif
        return appSupport.appendingPathComponent(folder, isDirectory: true)
    }

    /// The sidebar, the All Runs table and its inspector do not fit together.
    private var libraryInspectorNeedsRoom: Bool {
        isWindowNarrow && showsLibraryInspector && appState.workspaceMode == .workoutLibrary
    }

    private var sidebarVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: {
                switch storedSidebarVisibilityRaw {
                case "all":
                    return .all
                case "detailOnly":
                    return .detailOnly
                default:
                    return .automatic
                }
            },
            set: { visibility in
                if visibility == .all || visibility == .doubleColumn {
                    storedSidebarVisibilityRaw = "all"
                } else if visibility == .detailOnly {
                    storedSidebarVisibilityRaw = "detailOnly"
                } else {
                    storedSidebarVisibilityRaw = "automatic"
                }
            }
        )
    }

    private func handleFileImporterResult(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            // Keep security-scoped access alive for the full async import.
            let scoped = SecurityScopedURL(url)
            Task {
                await imports.importWorkout(from: url)
                _ = scoped // prevent early deallocation
            }
        case .failure(let error):
            appState.presentError(error.localizedDescription)
        }
    }

    private func handleArchiveImporterResult(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await imports.waitForOpenedFiles()
                imports.beginArchiveImport(from: url)
            }
        case .failure(let error):
            appState.presentError(error.localizedDescription)
        }
    }

    private func handleAppleHealthImporterResult(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await imports.waitForOpenedFiles()
                imports.beginAppleHealthImport(from: url)
            }
        case .failure(let error):
            appState.presentError(error.localizedDescription)
        }
    }

    /// Dismissing the archive sheet cancels a running import, otherwise
    /// closes the session.
    private var archiveSessionPresented: Binding<Bool> {
        Binding(
            get: { imports.archiveSession != nil },
            set: { isPresented in
                guard !isPresented else { return }
                if imports.archiveSession?.phase == .importing {
                    imports.cancelArchiveImport()
                } else {
                    imports.dismissArchiveSession()
                }
            }
        )
    }

    /// Dismissing the FIT session sheet cancels a running import, otherwise
    /// closes the review.
    private var fitSessionImportPresented: Binding<Bool> {
        Binding(
            get: { imports.fitSessionImportSession != nil },
            set: { isPresented in
                guard !isPresented else { return }
                if imports.fitSessionImportSession?.phase == .importing {
                    imports.cancelFITSessionImport()
                } else {
                    imports.dismissFITSessionImport()
                }
            }
        )
    }

    /// Dismissing the Apple Health sheet cancels a scan or a running import,
    /// otherwise closes the review.
    private var appleHealthImportPresented: Binding<Bool> {
        Binding(
            get: { imports.appleHealthScan != nil || imports.appleHealthSession != nil },
            set: { isPresented in
                guard !isPresented else { return }
                if imports.appleHealthScan != nil || imports.appleHealthSession?.phase == .importing {
                    imports.cancelAppleHealthImport()
                } else {
                    imports.dismissAppleHealthSession()
                }
            }
        )
    }

    /// The window is disabled during operations whose progress has no sheet of
    /// its own.
    private var isWindowDisabled: Bool {
        switch appState.operationState {
        case .idle, .importingArchive, .importingFITSessions:
            // Batch progress UI lives in its sheet; keep the window usable.
            return false
        case .scanningArchive:
            // The Health sheet owns scan progress and can still be cancelled.
            return imports.appleHealthScan == nil
        case .loadingLibrary, .importing, .deleting, .scanningFITFile:
            return true
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibilityBinding) {
            SidebarView(
                workouts: appState.workouts,
                favoriteIDs: organization.favoriteWorkoutIDs,
                smartCollections: organization.smartCollections,
                libraryCount: appState.workouts.count,
                totalFavoriteCount: organization.favoriteWorkoutIDs.count,
                workoutWithID: appState.workout(id:),
                selection: Binding(
                    get: { sidebarSelection },
                    set: {
                        sidebarSelection = $0
                        appState.navigation.applySidebarSelection($0)
                    }
                ),
                onImport: { appState.showImporter = true },
                onArchiveImport: { appState.showArchiveImporter = true },
                onDelete: { workout in
                    Task { await appState.deleteWorkout(id: workout.id) }
                },
                onShowAllFavorites: {
                    appState.navigation.showAllFavoritesInLibrary()
                },
                onManageSmartCollections: {
                    appState.navigation.showWorkoutLibrary(restoreManualQuery: false)
                    // The presentation request is shared state so it survives
                    // mounting the All Runs destination from another workspace.
                    appState.showSmartCollectionsManager = true
                }
            )
            .opensDroppedFiles(with: imports)
        } detail: {
            workspaceDetail
                .fillsWorkspace()
                .opensDroppedFiles(with: imports)
                .toolbar { fitMapToolbarItem }
                .overlay {
                    WorkspaceOpeningRunIndicator(appState: appState, comparison: appState.comparisonViewModel)
                }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            isWindowNarrow = width < AppDesign.WindowLayout.sidebarAndInspectorWidth
        }
        .onChange(of: libraryInspectorNeedsRoom) { _, needsRoom in
            // The user brings the sidebar back. That widens the window, so
            // doing it here would undo itself.
            if needsRoom { storedSidebarVisibilityRaw = "detailOnly" }
        }
        .fileImporter(
            isPresented: $appState.showImporter,
            allowedContentTypes: UTType.supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImporterResult(result)
        }
        .fileImporter(
            isPresented: $appState.showArchiveImporter,
            allowedContentTypes: UTType.stravaArchiveTypes,
            allowsMultipleSelection: false
        ) { result in
            handleArchiveImporterResult(result)
        }
        .fileImporter(
            isPresented: $appState.showAppleHealthImporter,
            allowedContentTypes: UTType.appleHealthExportTypes,
            allowsMultipleSelection: false
        ) { result in
            handleAppleHealthImporterResult(result)
        }
        .sheet(isPresented: archiveSessionPresented) {
            if let session = imports.archiveSession {
                StravaArchiveImportView(
                    session: session,
                    onImport: { imports.confirmArchiveImport() },
                    onCancel: { imports.cancelArchiveImport() },
                    onDone: { imports.dismissArchiveSession() },
                    onViewImported: { imports.viewMostRecentImportedRun() },
                    onOpenHeatmap: { imports.openHeatmapAfterArchiveImport() }
                )
                .interactiveDismissDisabled(session.phase == .importing)
            }
        }
        .sheet(isPresented: fitSessionImportPresented) {
            if let session = imports.fitSessionImportSession {
                FITSessionImportView(
                    session: session,
                    onImport: { imports.confirmFITSessionImport() },
                    onCancel: { imports.cancelFITSessionImport() },
                    onDone: { imports.dismissFITSessionImport() },
                    onViewImported: { imports.viewMostRecentFITImportedRun() },
                    onOpenAllRuns: { imports.showAllRunsAfterFITImport() }
                )
                .interactiveDismissDisabled(session.phase == .importing)
            }
        }
        .sheet(isPresented: appleHealthImportPresented) {
            if let scan = imports.appleHealthScan {
                AppleHealthScanView(filename: scan.filename, onCancel: imports.cancelAppleHealthImport)
                    .interactiveDismissDisabled()
            } else if let session = imports.appleHealthSession {
                AppleHealthImportView(
                    session: session,
                    onImport: { imports.confirmAppleHealthImport() },
                    onCancel: { imports.cancelAppleHealthImport() },
                    onDone: { imports.dismissAppleHealthSession() },
                    onViewImported: { imports.viewMostRecentAppleHealthImportedRun() }
                )
                .interactiveDismissDisabled(session.phase == .importing)
            }
        }
        .alert("RunPlay Studio", isPresented: $appState.showingError, presenting: appState.errors.first) { error in
            Button("Got it", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            if let folder = error.oldLibraryFolder {
                Button("Move Aside and Start Fresh") {
                    Task { await appState.startFreshLibrary(movingOldLibraryTo: folder) }
                }
            }
        } message: { error in
            Text(error.message)
        }
        // `showingError` changes too early: the alert is then still closing.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
            appState.showNextError()
        }
        .task(name: "startApp") {
            // Capture the scene-restored values before startup can change the
            // live selection or tab.
            let restoredWorkoutID = storedSelectedWorkoutID
            let restoredTab = storedWorkoutDetailTabRaw
            await appState.startOnce()
            await appState.restoreSelectedWorkoutFromStorage(restoredWorkoutID)
            // Startup may have stored its fallback selection meanwhile.
            storedSelectedWorkoutID = appState.workoutIDToRemember?.uuidString ?? ""
            appState.workoutDetailTabRaw = WorkoutDetailView.ViewTab(rawValue: restoredTab)?.rawValue
                ?? WorkoutDetailView.ViewTab.overview.rawValue
        }
        .onChange(of: appState.workoutIDToRemember) { _, id in
            let value = id?.uuidString ?? ""
            if storedSelectedWorkoutID != value {
                storedSelectedWorkoutID = value
            }
        }
        .onChange(of: appState.workoutDetailTabRaw) { _, raw in
            if storedWorkoutDetailTabRaw != raw {
                storedWorkoutDetailTabRaw = raw
            }
        }
        .disabled(isWindowDisabled)
        .onOpenURL { imports.openFiles([$0]) }
        .onChange(of: undoManager, initial: true) { _, manager in
            appState.libraryUndo.undoManager = manager
        }
        .overlay {
            operationStateOverlay
        }
        .focusedSceneValue(\.appWorkspaceActions, AppWorkspaceActions(
            showPersonalHeatmap: { appState.navigation.showPersonalHeatmap() },
            showTrends: { appState.navigation.showTrends() },
            showPersonalRecords: { appState.navigation.showPersonalRecords() },
            showRouteGroups: { appState.navigation.showRouteGroups() },
            showAllRuns: { appState.navigation.showWorkoutLibrary(restoreManualQuery: true) },
            importFile: { appState.showImporter = true },
            importStravaArchive: { appState.showArchiveImporter = true },
            importAppleHealthExport: { appState.showAppleHealthImporter = true }
        ))
        .focusedSceneValue(\.appPresentationActions, AppPresentationActions(
            showKeyboardShortcuts: { showKeyboardShortcuts = true }
        ))
        .focusedSceneValue(\.sheetPresentationActive, isSheetPresented)
        .sheet(isPresented: $showKeyboardShortcuts) {
            KeyboardShortcutsHelpView()
        }
        .onPreferenceChange(CommandBlockingPresentationPreferenceKey.self) {
            descendantPresentationActive = $0
        }
        .onChange(of: showKeyboardShortcuts || descendantPresentationActive, initial: true) { _, isActive in
            appState.isViewPresentationActive = isActive
        }
        .onReceive(NotificationCenter.default.publisher(for: .runPlayWorkspaceCommand)) { notification in
            guard let command = notification.object as? AppWorkspaceCommand else { return }
            appState.navigation.handleWorkspaceCommand(command)
        }
        .onChange(of: appState.navigation.sidebarSelection) { _, selection in
            sidebarSelection = selection
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                appState.replayController.pause()
            }
        }
        .onDisappear {
            appState.replayController.pause()
        }
        .frame(
            minWidth: AppDesign.WindowLayout.minimumContentWidth,
            minHeight: AppDesign.WindowLayout.minimumContentHeight
        )
    }

    /// One Fit Map item for every map (workout, comparison, heatmap, route),
    /// driving the same focused action as View ▸ Fit Map.
    private var fitMapToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if let mapActions {
                let definition = CommandRegistry.definition(for: .mapFit)
                Button {
                    mapActions.fit()
                } label: {
                    Label {
                        Text(definition.menuTitle)
                    } icon: {
                        Image(systemName: "viewfinder")
                    }
                }
                .help(definition.purpose)
                .disabled(!mapActions.isAvailable())
            }
        }
    }

    /// The workspace shown in the detail column.
    ///
    /// Extracted so the whole column can be pinned to the window in one
    /// place — see `fillsWorkspace()`.
    @ViewBuilder
    private var workspaceDetail: some View {
        switch appState.workspaceMode {
        case .personalHeatmap:
            PersonalHeatmapView(appState: appState, viewModel: appState.personalHeatmap)
        case .trends:
            TrendsView(appState: appState, viewModel: appState.trends, organization: appState.libraryOrganization)
        case .personalRecords:
            PersonalRecordsView(appState: appState, viewModel: appState.personalRecords, organization: appState.libraryOrganization)
        case .routeGroups:
            RoutesView(appState: appState, viewModel: appState.routeGroupsViewModel)
        case .workoutLibrary:
            WorkoutLibraryView(appState: appState, viewModel: appState.workoutLibrary, organization: appState.libraryOrganization)
        case .comparison:
            if appState.selectedWorkout != nil {
                CompareView(appState: appState, comparison: appState.comparisonViewModel)
            } else {
                EmptyStateView(onImport: { appState.showImporter = true }, onArchiveImport: { appState.showArchiveImporter = true })
            }
        case .workout:
            if let workout = appState.selectedWorkout {
                WorkoutDetailView(workout: workout, appState: appState)
                    .focusedSceneValue(\.exportActions, exportCommandRelay.actions(for: workout))
                    .toolbar {
                        ToolbarItemGroup(placement: .primaryAction) {
                            if appState.workspaceMode == .comparison {
                                Button(action: { appState.comparisonViewModel.clearComparison() }) {
                                    Label("End Comparison", systemImage: "rectangle.split.2x1")
                                        .labelStyle(.titleAndIcon)
                                }
                                .help("Exit comparison mode")
                            } else if !appState.comparisonViewModel.availableForComparison.isEmpty {
                                Button(action: { appState.comparisonViewModel.openComparison(id: appState.comparisonViewModel.availableForComparison.first?.id) }) {
                                    Label("Compare", systemImage: "rectangle.split.2x1")
                                        .labelStyle(.titleAndIcon)
                                }
                                .help("Compare with another run")
                                .accessibilityLabel("Compare runs")
                            } else if appState.workouts.count < 2 {
                                Button(action: { appState.comparisonViewModel.enterEmptyComparisonMode() }) {
                                    Label("Compare", systemImage: "rectangle.split.2x1")
                                        .labelStyle(.titleAndIcon)
                                }
                                .help("Import another run to compare")
                                .accessibilityLabel("Compare runs")
                            }

                            ExportView(
                                workout: workout,
                                segments: appState.detectedSegments,
                                analysisContext: appState.cachedAnalysisContext(for: workout),
                                announcementPolicy: appState.announcementPolicy,
                                commandRelay: exportCommandRelay
                            )
                        }
                    }
            } else {
                EmptyStateView(onImport: { appState.showImporter = true }, onArchiveImport: { appState.showArchiveImporter = true })
            }
        }
    }

    @ViewBuilder
    private var operationStateOverlay: some View {
        switch appState.operationState {
        case .loadingLibrary:
            ProgressView("Loading workout library…")
                .padding()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading workout library")
        case .importing(let filename):
            ProgressView("Importing \(filename)…")
                .padding()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Importing \(filename)")
        case .deleting:
            ProgressView("Deleting…")
                .padding()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Deleting stored workout copy")
        case .scanningArchive(let filename):
            if imports.appleHealthScan == nil {
                ProgressView("Scanning \(filename)…")
                    .padding()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Scanning archive \(filename)")
            }
        case .importingArchive:
            // Progress lives in the archive sheet.
            EmptyView()
        case .scanningFITFile(let filename):
            ProgressView("Scanning \(filename)…")
                .padding()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Scanning FIT file \(filename)")
        case .importingFITSessions:
            // Progress lives in the FIT sessions sheet.
            EmptyView()
        case .idle:
            EmptyView()
        }
    }
}
