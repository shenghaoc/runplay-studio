#if DEBUG
import SwiftUI

/// Shows the app window in Dark for the README screenshot when
/// `DemoScreenshotTests` launches it with `flag`. macOS ignores an
/// `-AppleInterfaceStyle` launch argument, so the window content asks for it.
enum DemoDarkAppearance {
    static let flag = "--demo-dark-appearance"

    /// `nil` keeps the system appearance.
    static var colorScheme: ColorScheme? {
        CommandLine.arguments.contains(flag) ? .dark : nil
    }
}
#endif
