import AppIntents
import SwiftUI
import RunPlayCore

/// The SwiftUI app. `RunPlayStudioEntryPoint` is the process entry point and
/// launches it.
struct RunPlayStudioApp: App {
    @NSApplicationDelegateAdaptor(OpenedFilesDelegate.self) private var openedFilesDelegate
    @State private var appState: AppState

    init() {
        let libraryRoot = ContentView.defaultLibraryRoot
        // The one announcer of the process: every model and view that speaks
        // receives it from here, so duplicate suppression is app-wide.
        let appState = AppState(
            libraryRoot: libraryRoot,
            accessibilityAnnouncer: AccessibilityAnnouncer()
        )
        _appState = State(wrappedValue: appState)
        openedFilesDelegate.openFiles = { [imports = appState.imports] in imports.openFiles($0) }
        // Shortcuts and Spotlight reach the library through the same state.
        AppDependencyManager.shared.add(dependency: appState)
        if RunSpotlightIndexer.isEnabled(environment: ProcessInfo.processInfo.environment) {
            RunSpotlightIndexer.keepInStep(with: appState, index: SpotlightRunIndex())
        }
        // Shared replay videos outlive their sheet; old ones go here.
        Task.detached(name: "removeStaleVideos", priority: .utility) {
            TemporaryReplayVideo.removeStale(in: FileManager.default.temporaryDirectory)
            // Quick Look copies of route photos that a crash left behind.
            RunPhotosModel.removeStalePreviews()
        }
    }

    var body: some Scene {
        Window("RunPlay Studio", id: "main") {
            ContentView(appState: appState)
                #if DEBUG
                .preferredColorScheme(DemoDarkAppearance.colorScheme)
                #endif
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1200, height: 800)
        .defaultWindowPlacement { _, context in
            let visibleRect = context.defaultDisplay.visibleRect
            let width = min(1200, max(720, visibleRect.width - 80))
            let height = min(800, max(500, visibleRect.height - 120))
            return WindowPlacement(
                size: CGSize(width: width, height: height)
            )
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.automatic)
        .commands {
            WorkoutViewCommands()
        }
        Settings {
            SettingsView(appState: appState)
        }
    }
}
