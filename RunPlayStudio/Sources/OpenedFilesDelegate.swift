import AppKit

/// Receives the opened files that SwiftUI does not pass to `onOpenURL`.
///
/// When several files are opened at once, a `Window` scene passes only the
/// first to `onOpenURL` and the rest here (docs/rulings.md). Files that arrive
/// before the app has set `openFiles` wait for it.
final class OpenedFilesDelegate: NSObject, NSApplicationDelegate {
    private var waitingFiles: [URL] = []

    var openFiles: (([URL]) -> Void)? {
        didSet {
            guard let openFiles, !waitingFiles.isEmpty else { return }
            openFiles(waitingFiles)
            waitingFiles = []
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let openFiles {
            openFiles(urls)
        } else {
            waitingFiles += urls
        }
    }
}
