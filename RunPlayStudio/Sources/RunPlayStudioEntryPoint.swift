import Foundation
import SwiftUI

/// Process entry point.
///
/// A normal launch goes straight to the SwiftUI app. Debug builds also accept
/// the headless `--demo-assets` mode of docs/demo-assets.md: it renders the
/// README demo media through the export services and exits without creating `AppState`, opening a window, or reading the workout
/// library. Release builds contain no such mode.
@main
enum RunPlayStudioEntryPoint {
    static func main() {
        #if DEBUG
        if DemoAssetCommandLine.isRequested(by: CommandLine.arguments) {
            DemoAssetCommand.runAndExit(arguments: CommandLine.arguments)
        }
        #endif
        RunPlayStudioApp.main()
    }
}
