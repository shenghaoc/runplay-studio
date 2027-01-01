import AppKit
import Foundation
import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// Edit > Copy and the Services menu in the tables. No test copies: that would
/// replace the user's clipboard.
@Suite struct CopiedRowsTests {
    private let splits = (1...3).map { index in
        RunSplit(splitIndex: index, distanceMeters: 1_000, elapsedSeconds: 300, paceSecondsPerKilometer: 300,
                 startDistanceMeters: Double(index - 1) * 1_000, endDistanceMeters: Double(index) * 1_000)
    }

    /// The table in a window that is never on screen. AppKit asks the
    /// responders in the same way as for a visible one.
    @Test func testCopyAndServicesGetTheSelectedSplits() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 500), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SplitTableView(splits: splits, recordedLaps: []))
        window.layoutIfNeeded()
        let table = try #require(window.contentView.flatMap(Self.table))
        #expect(table.allowsMultipleSelection)
        #expect(window.makeFirstResponder(table))
        #expect(!canCopy(in: window))
        #expect(try textForServices(in: window) == nil)

        table.selectRowIndexes([0, 2], byExtendingSelection: false)
        let deadline = ContinuousClock.now + .seconds(5)
        while !canCopy(in: window), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(canCopy(in: window))

        #expect(try textForServices(in: window)
            == CopiedRows.splits(splits, selection: [splits[0].id, splits[2].id]).first)
    }

    /// What a service gets, on a pasteboard of the test's own.
    private func textForServices(in window: NSWindow) throws -> String? {
        let requestor = try #require(
            window.firstResponder?.validRequestor(forSendType: .string, returnType: nil) as? any NSServicesMenuRequestor
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let isWritten = requestor.writeSelection?(to: pasteboard, types: [.string]) ?? false
        return isWritten ? pasteboard.string(forType: .string) : nil
    }

    @Test func testOneTextHoldsTheSelectedRowsInTableOrder() throws {
        let copied = CopiedRows.splits(splits, selection: [splits[2].id, splits[0].id])
        #expect(copied.count == 1)
        let lines = try #require(copied.first).split(separator: "\n")
        #expect(lines.map { $0.prefix { $0 != "\t" } } == ["Split", "1", "3"])
        #expect(CopiedRows.splits(splits, selection: [UUID()]).isEmpty)

        let laps = [RecordedLap(lapIndex: 1), RecordedLap(lapIndex: 2)]
        #expect(CopiedRows.recordedLaps(laps, selection: laps[1].id).first?.contains("\n2\t") == true)
        #expect(CopiedRows.recordedLaps(laps, selection: nil).isEmpty)
    }

    private func canCopy(in window: NSWindow) -> Bool {
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        guard let target = window.firstResponder?.target(of: copy) else { return false }
        if let validator = target as? any NSMenuItemValidation { return validator.validateMenuItem(copy) }
        return (target as? any NSUserInterfaceValidations)?.validateUserInterfaceItem(copy) ?? true
    }

    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
    }
}

private extension NSResponder {
    func target(of item: NSMenuItem) -> NSResponder? {
        var next: NSResponder? = self
        while let responder = next {
            if let action = item.action, responder.responds(to: action) { return responder }
            next = responder.nextResponder
        }
        return nil
    }
}
