import AppKit
import RunPlayCore
import SwiftUI
import Testing
@testable import RunPlayStudio

/// The column headers of All Runs and the Sort menu set one sort mode.
@Suite struct LibraryColumnSortTests {
    @Test func testEveryModeExceptLibraryOrderHasAColumn() {
        for mode in WorkoutLibrarySort.allCases {
            #expect(LibraryColumnSort(mode: mode)?.mode == (mode == .libraryOrder ? nil : mode))
        }
    }

    /// The real table in a window that is never on screen, with the clicks
    /// that AppKit reports for a header.
    @Test func testHeadersAndSortModeAgree() async throws {
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.libraryLoader.loadSampleWorkouts()
        let library = appState.workoutLibrary
        await library.queryTask?.value
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_300, height: 600), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: WorkoutLibraryView(appState: appState, viewModel: library, organization: appState.libraryOrganization)
        )
        window.layoutIfNeeded()
        let table = try #require(window.contentView.flatMap(Self.table))
        func header(_ title: String) throws -> NSTableColumn {
            try #require(table.tableColumns.first { $0.title == title })
        }

        #expect(table.tableColumns.filter { $0.sortDescriptorPrototype != nil }.map(\.title)
            == ["Date", "Name", "Distance", "Active Pace", "Elapsed"])
        #expect(shownSort(table) == "Date descending")

        // A first click, and a second one that reverses it.
        let clicks: [(String, WorkoutLibrarySort, WorkoutLibrarySort)] = [
            ("Name", .nameAZ, .nameZA), ("Distance", .distanceLongest, .distanceShortest),
            ("Active Pace", .paceFastest, .paceSlowest), ("Elapsed", .elapsedLongest, .elapsedShortest),
            ("Date", .dateNewest, .dateOldest),
        ]
        for (title, first, second) in clicks {
            for mode in [first, second] {
                try click(header(title), in: table)
                #expect(library.sort == mode)
                await library.queryTask?.value
            }
        }

        // The menu and a smart collection set the mode without the header.
        library.sort = .libraryOrder
        #expect(await waitUntil { shownSort(table) == nil })
        library.sort = .paceSlowest
        #expect(await waitUntil { shownSort(table) == "Active Pace descending" })
        try click(header("Active Pace"), in: table)
        #expect(library.sort == .paceFastest)
    }

    private func click(_ column: NSTableColumn, in table: NSTableView) throws {
        let current = table.sortDescriptors.first
        let prototype = try #require(column.sortDescriptorPrototype)
        let isSorted = current?.key == prototype.key
        table.sortDescriptors = [isSorted ? try #require(current?.reversedSortDescriptor as? NSSortDescriptor) : prototype]
    }

    private func shownSort(_ table: NSTableView) -> String? {
        guard let sort = table.sortDescriptors.first,
              let column = table.tableColumns.first(where: { $0.sortDescriptorPrototype?.key == sort.key })
        else { return nil }
        return "\(column.title) \(sort.ascending ? "ascending" : "descending")"
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
    }
}
