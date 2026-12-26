import AppIntents
import AppKit
import Foundation

/// Opens a library run in the main window. Shortcuts runs it as an action,
/// and Spotlight runs it when the user opens a run from the search results.
///
/// The intent runs in the foreground, so the system starts the app when it
/// is closed. Closing the window quits the app, so a running app has its
/// window, but the window can be minimised or the app hidden.
struct OpenRunIntent: OpenIntent {
    static let title = LocalizedStringResource("Open Run")
    static let description = IntentDescription(LocalizedStringResource("Opens a run from your library in RunPlay Studio."))
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Run")
    var target: RunEntity

    @Dependency private var appState: AppState

    func perform() async throws -> some IntentResult {
        try await appState.openRunFromOutside(id: target.id)
        await MainWindow.present()
        return .result()
    }
}

/// Why `OpenRunIntent` did not open a run; the system shows the text.
nonisolated enum RunIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    /// The run was deleted, or the library that holds it is not the open one.
    case runNotInLibrary
    /// A sheet is open, or an import or deletion is in progress.
    case appIsBusy
    /// The run's file could not be read; the app shows the reason.
    case runCouldNotBeOpened

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .runNotInLibrary:
            LocalizedStringResource("This run is no longer in your RunPlay Studio library.")
        case .appIsBusy:
            LocalizedStringResource("RunPlay Studio is busy. Finish or close what is open in the app, then try again.")
        case .runCouldNotBeOpened:
            LocalizedStringResource("RunPlay Studio could not open this run.")
        }
    }
}

/// The app's one window, for a caller that is not a view.
enum MainWindow {
    /// Brings the app and its window to the front, as a click on the Dock
    /// icon does: a minimised window comes back and a hidden app shows.
    static func present() {
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
    }
}
