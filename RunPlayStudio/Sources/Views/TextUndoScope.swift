import SwiftUI

/// Gives the text fields inside it an undo history of their own.
///
/// AppKit takes the undo manager from the first view up the responder chain
/// that has one. Command-Z in one of these fields therefore acts on its text
/// and never reaches the library edits on the window's undo stack.
struct TextUndoScope<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let view = HostingView(rootView: content)
        // The enclosing layout decides the size.
        view.sizingOptions = []
        return view
    }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }

    private final class HostingView: NSHostingView<Content> {
        private let textUndoManager = UndoManager()

        override var undoManager: UndoManager? { textUndoManager }
    }
}
