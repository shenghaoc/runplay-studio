import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The columns of an inset-style review table in a sheet, whose minimum
/// width follows from the columns' ideal widths.
protocol InsetTableColumnLayout: CaseIterable {
    /// Width the column starts at.
    var idealWidth: CGFloat { get }
}

enum SheetScrollerStyle: Equatable {
    case overlay
    case legacy

    /// Space a legacy scrollbar takes outside the table's clip view.
    var verticalReserve: CGFloat {
        guard self == .legacy else { return 0 }
        #if os(macOS)
        // macOS-only: AppKit defines the legacy scrollbar width.
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        #else
        return 15
        #endif
    }

    static var preferred: SheetScrollerStyle {
        #if os(macOS)
        // macOS-only: the host's preferred scroller style is an AppKit setting.
        NSScroller.preferredScrollerStyle == .legacy ? .legacy : .overlay
        #else
        .overlay
        #endif
    }

    static var didChangeNotification: Notification.Name {
        #if os(macOS)
        // macOS-only: AppKit posts the preferred scroller style change.
        NSScroller.preferredScrollerStyleDidChangeNotification
        #else
        Notification.Name("SheetScrollerStyleDidChange")
        #endif
    }
}

extension InsetTableColumnLayout {
    /// Width an inset-style table adds around its columns: 17 pt between
    /// neighbouring columns, and 16 pt at each outer edge (a 10 pt inset plus
    /// 6 pt of cell padding). Measured from `NSTableView` on macOS 27.
    static func chromeWidth(columnCount: Int) -> CGFloat {
        17 * CGFloat(max(columnCount - 1, 0)) + 2 * 16
    }

    /// Width the table needs to show every column at its ideal width.
    static var idealTableWidth: CGFloat {
        allCases.reduce(0) { $0 + $1.idealWidth } + chromeWidth(columnCount: allCases.count)
    }

    /// Legacy vertical scrollbars use space outside the table's clip view;
    /// reserve it before the table needs it so gaining rows cannot clip a column.
    static func minimumSheetWidth(
        scrollerStyle: SheetScrollerStyle,
        visibleFrameWidth: CGFloat?
    ) -> CGFloat {
        let fullWidth = idealTableWidth + scrollerStyle.verticalReserve
        return min(fullWidth, maximumSheetWidth(visibleFrameWidth: visibleFrameWidth) ?? fullWidth)
    }

    static func maximumSheetWidth(visibleFrameWidth: CGFloat?) -> CGFloat? {
        visibleFrameWidth.map { max(1, $0 - 16) }
    }
}

#if os(macOS)
// macOS-only: NSWindow, NSApplication and NSScreen report the presenting sheet's screen.

/// Follow the actual presenting window, not whichever display is primary.
struct SheetScreenProbe: NSViewRepresentable {
    var reportWidth: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.reportWidth = reportWidth
        return view
    }

    func updateNSView(_ view: ScreenView, context: Context) {
        view.reportWidth = reportWidth
        view.publishWidth()
    }

    final class ScreenView: NSView {
        var reportWidth: ((CGFloat) -> Void)?
        private var lastWidth: CGFloat?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(screenChanged),
                name: NSWindow.didChangeScreenNotification, object: nil
            )
            center.addObserver(
                self, selector: #selector(screenChanged),
                name: NSApplication.didChangeScreenParametersNotification, object: nil
            )
            publishWidth()
        }

        @objc private func screenChanged(_ notification: Notification) {
            if let changedWindow = notification.object as? NSWindow,
               changedWindow !== window && changedWindow !== window?.sheetParent {
                return
            }
            publishWidth()
        }

        func publishWidth() {
            guard let width = (window?.sheetParent ?? window)?.screen?.visibleFrame.width,
                  width != lastWidth else { return }
            lastWidth = width
            // SwiftUI may be attaching or updating this representable.
            Task { @MainActor [weak self] in
                guard let self, self.window != nil, self.lastWidth == width else { return }
                self.reportWidth?(width)
            }
        }
    }
}

enum SheetScreenMetrics {
    static var initialVisibleFrameWidth: CGFloat? {
        let keyWindow = NSApp.keyWindow
        let initialScreen = (keyWindow?.sheetParent ?? keyWindow)?.screen ?? NSScreen.main
        return initialScreen?.visibleFrame.width
    }
}
#else
struct SheetScreenProbe: View {
    var reportWidth: (CGFloat) -> Void
    var body: some View { EmptyView() }
}

enum SheetScreenMetrics {
    static var initialVisibleFrameWidth: CGFloat? { nil }
}
#endif
