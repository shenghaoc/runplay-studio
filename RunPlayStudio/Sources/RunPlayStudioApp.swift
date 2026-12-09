import SwiftUI
import RunPlayCore
import AppKit

enum StudioSettingsTab: Hashable {
    case athlete, elevation, watchFolders
}

/// The SwiftUI app. `RunPlayStudioEntryPoint` is the process entry point and
/// launches it.
@MainActor
struct RunPlayStudioApp: App {
    @NSApplicationDelegateAdaptor(AppTerminationCoordinator.self)
    private var terminationCoordinator
    @StateObject private var appState: AppState
    @StateObject private var sessionController: AppSessionController
    @State private var settingsTab: StudioSettingsTab = .athlete

    init() {
        let libraryRoot = ContentView.defaultLibraryRoot
        // The one announcer of the process: every model and view that speaks
        // receives it from here, so duplicate suppression is app-wide.
        let appState = AppState(
            libraryRoot: libraryRoot,
            accessibilityAnnouncer: AccessibilityAnnouncer()
        )
        let sessionController = AppSessionController(
            appState: appState,
            store: FileAppSessionStore(rootURL: libraryRoot)
        )
        appState.sessionController = sessionController
        _appState = StateObject(wrappedValue: appState)
        _sessionController = StateObject(wrappedValue: sessionController)
        terminationCoordinator.sessionController = sessionController
    }

    var body: some Scene {
        Window("RunPlay Studio", id: "main") {
            ContentView(
                appState: appState,
                sessionController: sessionController
            )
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
            WorkoutViewCommands(settingsTab: $settingsTab)
        }
        Settings {
            TabView(selection: $settingsTab) {
                AthleteProfileSettingsView(appState: appState, trainingLoad: appState.trainingLoad)
                    .tabItem {
                        Label("Athlete", systemImage: "figure.run")
                    }
                    .tag(StudioSettingsTab.athlete)
                ElevationSettingsView(appState: appState, elevation: appState.elevationCorrection)
                    .tabItem {
                        Label("Elevation", systemImage: "mountain.2")
                    }
                    .tag(StudioSettingsTab.elevation)
                if let coordinator = appState.imports.watchFolderCoordinator {
                    WatchFolderSettingsView(coordinator: coordinator)
                        .tabItem {
                            Label("Watch Folders", systemImage: "folder.badge.gearshape")
                        }
                        .tag(StudioSettingsTab.watchFolders)
                }
            }
        }
    }
}
