import AppKit

/// The app events that SwiftUI does not handle by itself: several opened
/// files, and a quit during an edit.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var waitingFiles: [URL] = []

    /// Receives the opened files that SwiftUI does not pass to `onOpenURL`.
    ///
    /// When several files are opened at once, a `Window` scene passes only the
    /// first to `onOpenURL` and the rest here (docs/rulings.md). Files that
    /// arrive before the app has set `openFiles` wait for it.
    var openFiles: (([URL]) -> Void)? {
        didSet {
            guard let openFiles, !waitingFiles.isEmpty else { return }
            openFiles(waitingFiles)
            waitingFiles = []
        }
    }

    /// Saves the text that is being edited. Returns the saves that have not
    /// ended, or nil when there are none.
    var endEditing: () -> Task<Void, Never>? = { nil }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let openFiles {
            openFiles(urls)
        } else {
            waitingFiles += urls
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        prepareToQuit(windows: sender.windows) { sender.reply(toApplicationShouldTerminate: true) }
    }

    /// Calls `quit` when the saves have ended, unless the app can quit now. A
    /// save that fails does not stop the quit.
    func prepareToQuit(windows: [NSWindow], quit: @escaping () -> Void) -> NSApplication.TerminateReply {
        for window in windows {
            // Takes over a text that the input method is still composing.
            (window.firstResponder as? NSTextView)?.unmarkText()
            window.makeFirstResponder(nil)
        }
        guard let saves = endEditing() else { return .terminateNow }
        Task {
            await saves.value
            quit()
        }
        return .terminateLater
    }
}
