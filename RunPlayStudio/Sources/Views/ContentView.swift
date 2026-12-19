import SwiftUI
import RunPlayCore
import AppKit
import UniformTypeIdentifiers

/// Manages security-scoped resource access for the lifetime of an async import.
///
/// On macOS, files selected via `NSOpenPanel`/`.fileImporter` may require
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

/// Supported import file types for the Swift Package app path.
/// Generic data keeps custom .tcx/.fit files selectable; importer validation
/// still rejects unsupported extensions with a clear error.
extension UTType {
    static let supportedImportTypes: [UTType] = [.data]
    static let stravaArchiveTypes: [UTType] = [.zip]
    /// An Apple Health export is delivered as the same container shape.
    static let appleHealthExportTypes: [UTType] = [.zip]
}

/// Main content view with sidebar, 3D route view, and detail panels.
struct ContentView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var sessionController: AppSessionController
    /// The sidebar lists smart collections and favourites.
    @ObservedObject private var organization: LibraryOrganizationModel
    /// The import sheets and their progress.
    @ObservedObject private var imports: WorkoutImportModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var sidebarSelection: SidebarSelection?
    @State private var showKeyboardShortcuts = false
    @State private var descendantPresentationActive = false
    @State private var exportCommandRelay = ExportCommandRelay()
    /// The visible map's actions, for the Fit Map toolbar item.
    @FocusedValue(\.mapActions) private var mapActions

    init(appState: AppState, sessionController: AppSessionController) {
        self.appState = appState
        self.sessionController = sessionController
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
    /// environment, so a Release test launch otherwise opens — and, on an
    /// analysis version bump, rewrites — the real dogfood library. The override
    /// is opt in and absent from normal launches.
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

    private var sidebarVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: {
                switch appState.sidebarVisibilityRaw {
                case "all":
                    return .all
                case "detailOnly":
                    return .detailOnly
                default:
                    return .automatic
                }
            },
            set: { visibility in
                let raw: String
                if visibility == .all || visibility == .doubleColumn {
                    raw = "all"
                } else if visibility == .detailOnly {
                    raw = "detailOnly"
                } else {
                    raw = "automatic"
                }
                appState.sidebarVisibilityRaw = raw
                appState.requestSessionSave()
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
            appState.errorMessage = error.localizedDescription
            appState.showingError = true
        }
    }

    private func handleArchiveImporterResult(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            imports.beginArchiveImport(from: url)
        case .failure(let error):
            appState.errorMessage = error.localizedDescription
            appState.showingError = true
        }
    }

    private func handleAppleHealthImporterResult(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            imports.beginAppleHealthImport(from: url)
        case .failure(let error):
            appState.errorMessage = error.localizedDescription
            appState.showingError = true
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

    /// The window is disabled while the workspace restores and during
    /// operations whose progress has no sheet of its own.
    private var isWindowDisabled: Bool {
        if sessionController.isRestoring {
            return true
        }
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
                        guard !sessionController.isRestoring else { return }
                        appState.navigation.applySidebarSelection($0)
                    }
                ),
                onImport: { appState.showImporter = true },
                onArchiveImport: { appState.showArchiveImporter = true },
                watchFolderCoordinator: appState.imports.watchFolderCoordinator,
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
        } detail: {
            workspaceDetail
                .fillsWorkspace()
                .toolbar { fitMapToolbarItem }
                .overlay {
                    WorkspaceOpeningRunIndicator(appState: appState, comparison: appState.comparisonViewModel)
                }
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
        .alert("RunPlay Studio", isPresented: $appState.showingError) {
            Button("Got it") { appState.errorMessage = nil }
        } message: {
            Text(appState.errorMessage ?? studioLocalized("Something went wrong. Please try again."))
        }
        .task(name: "startSession") {
            await sessionController.startIfNeeded()
        }
        .disabled(isWindowDisabled)
        .overlay {
            if sessionController.isRestoring {
                ProgressView("Restoring workspace…")
                    .padding()
            } else {
                operationStateOverlay
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 6) {
                if let progress = appState.libraryUpgradeProgress {
                    LibraryUpgradeStrip(progress: progress)
                }
                // Non-modal watch-folder review banner: never blocks the
                // window; sits above content only while a FIT review is queued.
                if let coordinator = appState.imports.watchFolderCoordinator {
                    WatchFolderReviewBanner(coordinator: coordinator) {
                        coordinator.presentPendingReview()
                    }
                    .animation(.default, value: coordinator.pendingReviewBanner)
                }
            }
            .animation(.default, value: appState.libraryUpgradeProgress == nil)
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
        .onReceive(NotificationCenter.default.publisher(for: .runPlayWorkspaceCommand)) { notification in
            guard let command = notification.object as? AppWorkspaceCommand else { return }
            appState.navigation.handleWorkspaceCommand(command)
        }
        .onChange(of: appState.navigation.sidebarSelection) { _, selection in
            sidebarSelection = selection
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active else { return }
            Task {
                await sessionController.pauseReplayAndFlush()
            }
        }
        .onDisappear {
            Task {
                await sessionController.pauseReplayAndFlush()
            }
        }
        .frame(
            minWidth: AppDesign.WindowLayout.minimumContentWidth,
            minHeight: AppDesign.WindowLayout.minimumContentHeight
        )
    }

    /// The workspace shown in the detail column.
    ///
    /// Extracted so the whole column can be pinned to the window in one
    /// place — see `fillsWorkspace()`.
    /// One Fit Map item for every map (workout, comparison, heatmap),
    /// driving the same focused action as View ▸ Fit Map. It replaces a
    /// Fit button drawn over each map.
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
                            if appState.isComparing {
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
