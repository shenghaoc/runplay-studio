#if DEBUG
import AppKit

/// Shows the whole app in Dark for the README screenshot when
/// `DemoScreenshotTests` launches it with `flag`. AppKit ignores an
/// `-AppleInterfaceStyle` launch argument, so the app sets it.
@MainActor
enum DemoDarkAppearance {
    static let flag = "--demo-dark-appearance"

    static func applyIfRequested() {
        guard CommandLine.arguments.contains(flag) else { return }
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}
#endif
