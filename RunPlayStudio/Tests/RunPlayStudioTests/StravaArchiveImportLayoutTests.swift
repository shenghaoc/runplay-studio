import SwiftUI
import AppKit
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The Strava archive review table must fit its sheet, and its widest labels
/// must fit their columns.
///
/// Regression context: the sheet declared a 720 pt minimum width of its own
/// while its six columns needed 843 pt, so the table was laid out wider than
/// the sheet. The last 123 pt (Status and part of Format) were clipped at the
/// sheet's edge, behind an overlay scroller that is hidden at rest. The
/// Format column also cut "Unsupported", and the Type column cut long
/// activity types such as "Mountain Bike Ride".
@Suite struct StravaArchiveImportLayoutTests {

    private typealias Column = StravaArchiveTableColumn

    // MARK: - Width arithmetic

    @Test func testNoColumnStartsNarrowerThanItsMinimum() {
        for column in Column.allCases {
            #expect((column.minimumWidth ?? column.idealWidth) <= column.idealWidth, "\(column)")
        }
    }

    @Test func testSheetWidthUsesVisibleFrameAfterSideDock() {
        let display = NSRect(x: 0, y: 0, width: 1_024, height: 768)
        let visibleFrame = display.divided(atDistance: 192, from: .minXEdge).remainder
        #expect(visibleFrame.width == 832)
        #expect(Column.maximumSheetWidth(visibleFrameWidth: visibleFrame.width) == 816)
        for style in [SheetScrollerStyle.overlay, .legacy] {
            #expect(
                Column.minimumSheetWidth(scrollerStyle: style, visibleFrameWidth: visibleFrame.width) == 816
            )
        }
    }

    // MARK: - Hosted layout

    @Test func testVerticallyScrollingTableFitsWithOverlayScrollbars() throws {
        try assertVerticallyScrollingTableFits(style: .overlay)
    }

    @Test func testVerticallyScrollingTableFitsWithLegacyScrollbars() throws {
        try assertVerticallyScrollingTableFits(style: .legacy)
    }

    private func assertVerticallyScrollingTableFits(style: SheetScrollerStyle) throws {
        let sheetWidth = Column.minimumSheetWidth(scrollerStyle: style, visibleFrameWidth: nil)
        let rowCount = 48
        let root = sheet(makeSession((0..<rowCount).map { candidate(index: $0) }), scrollerStyle: style)
        let measuredWidth = NSHostingController(rootView: root)
            .sizeThatFits(in: CGSize(width: 1, height: 600))
            .width
        #expect(abs(measuredWidth - sheetWidth) <= 0.5, "the sheet's minimum width should follow its columns")
        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: sheetWidth, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let scrollView = try #require(
            scrollViews(in: host).first { $0.documentView is NSTableView },
            "the candidate table should be hosted in a scroll view"
        )
        let nativeStyle: NSScroller.Style = style == .legacy ? .legacy : .overlay
        scrollView.scrollerStyle = nativeStyle
        scrollView.tile()
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        #expect(scrollView.scrollerStyle == nativeStyle)

        let table = try #require(scrollView.documentView as? NSTableView)
        #expect(table.numberOfRows == rowCount)
        #expect(scrollView.hasVerticalScroller)
        #expect(table.frame.height > scrollView.contentView.bounds.height, "the fixture must scroll vertically")

        #expect(table.tableColumns.count == Column.allCases.count)
        for (column, tableColumn) in zip(Column.allCases, table.tableColumns) {
            #expect(abs(tableColumn.width - column.idealWidth) <= 0.5, "\(column) width")
            #expect(
                abs(tableColumn.minWidth - (column.minimumWidth ?? column.idealWidth)) <= 0.5,
                "\(column) minimum width"
            )
        }

        let frame = scrollView.convert(scrollView.bounds, to: host)
        #expect(frame.maxX <= host.bounds.width, "table ends past the sheet's edge: \(frame)")
        #expect(
            table.frame.width <= scrollView.contentView.bounds.width,
            "the columns need \(table.frame.width) pt in a \(scrollView.contentView.bounds.width) pt sheet"
        )
    }

    /// A label wider than its column wraps onto a second line, and its row
    /// grows to show it, instead of being cut to one line.
    @Test func testLongTypeAndStatusWrapOntoASecondLine() throws {
        let session = makeSession([
            candidate(index: 0),
            // "Conflicts with existing workout" is the one status wider than
            // its column. An import assigns it, not a scan.
            candidate(index: 1, type: "Mountain Bike Ride", status: .providerConflict),
        ])
        session.showRunningOnly = false
        let style = SheetScrollerStyle.preferred
        let host = NSHostingView(rootView: sheet(session, scrollerStyle: style))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Column.minimumSheetWidth(scrollerStyle: style, visibleFrameWidth: nil), height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let table = try #require(scrollViews(in: host).lazy.compactMap { $0.documentView as? NSTableView }.first)
        #expect(table.numberOfRows == 2)

        for column in [Column.type, .status] {
            let index = try #require(Column.allCases.firstIndex(of: column))
            let oneLine = try #require(table.view(atColumn: index, row: 0, makeIfNecessary: true)).fittingSize
            let wrapped = try #require(table.view(atColumn: index, row: 1, makeIfNecessary: true)).fittingSize
            #expect(wrapped.height > oneLine.height, "\(column) should wrap rather than truncate")
        }

        // A row takes its height from its cells when the table draws.
        window.displayIfNeeded()
        #expect(table.rect(ofRow: 1).height > table.rect(ofRow: 0).height, "the wrapped row should grow")
    }

    // MARK: - Labels

    /// The widest date in each supported language's region fits on one line:
    /// a two-digit month and day.
    @Test func testWidestDatesFitOnOneLine() throws {
        let timeZone = try #require(TimeZone(identifier: "UTC"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for identifier in ["en_US", "zh_CN", "zh_TW"] {
            var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
            style.locale = Locale(identifier: identifier)
            style.timeZone = timeZone
            for month in 1...12 {
                let date = try #require(
                    calendar.date(from: DateComponents(year: 2021, month: month, day: 28, hour: 10, minute: 3))
                )
                let text = date.formatted(style)
                let width = lineWidth(of: Text(text).font(AppDesign.Typography.compactLabel))
                #expect(width <= Column.date.idealWidth, "\(identifier): \(text)")
            }
        }
    }

    /// The Format column has a fixed width and its names are single words,
    /// which cannot wrap, so each must fit on one line.
    @Test func testEveryFormatFitsOneLine() {
        for format in WorkoutArchiveActivityFormat.allCases {
            assertFits(format.displayName, lines: 1, width: Column.format.idealWidth)
        }
    }

    /// A long Strava activity type wraps onto two lines between words, never
    /// through one. These are the widest types the import policy names.
    @Test func testWidestActivityTypesWrapBetweenWordsOntoTwoLines() {
        let types = [
            "Weight Training",
            "Backcountry Ski",
            "Open Water Swim",
            "Stand Up Paddling",
            "Mountain Bike Ride",
        ]
        for type in types {
            assertFits(type, lines: 2, width: Column.type.idealWidth)
        }
    }

    @Test func testEveryStatusFitsTwoLinesAndUnsupportedActivityTypeFitsOne() {
        for status in WorkoutArchiveCandidateStatus.allCases {
            assertFits(status.userFacingSummary, lines: 2, width: Column.status.idealWidth)
        }
        assertFits(
            WorkoutArchiveCandidateStatus.unsupportedActivityType.userFacingSummary,
            lines: 1,
            width: Column.status.idealWidth
        )
    }

    // MARK: - Helpers

    private func sheet(
        _ session: ArchiveImportSession,
        scrollerStyle: SheetScrollerStyle
    ) -> StravaArchiveImportView {
        StravaArchiveImportView(
            session: session,
            onImport: {},
            onCancel: {},
            onDone: {},
            onViewImported: {},
            onOpenHeatmap: {},
            scrollerStyle: scrollerStyle
        )
    }

    private func candidate(
        index: Int,
        type: String = "Run",
        status: WorkoutArchiveCandidateStatus = .ready
    ) -> WorkoutArchiveCandidate {
        WorkoutArchiveCandidate(
            id: "layout-\(index)",
            archiveRelativePath: "activities/\(index + 1).fit.gz",
            providerActivityID: "\(index + 1)",
            activityName: "Layout Run \(index + 1)",
            activityType: type,
            activityDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400),
            format: .fitGzip,
            status: status,
            isSelectedByDefault: status.isImportableByDefault,
            archiveOrder: index
        )
    }

    private func makeSession(_ candidates: [WorkoutArchiveCandidate]) -> ArchiveImportSession {
        return ArchiveImportSession(
            archiveURL: URL(fileURLWithPath: "/tmp/layout.zip"),
            scanResult: WorkoutArchiveScanResult(
                candidates: candidates,
                diagnostics: WorkoutArchiveScanDiagnostics(archiveName: "layout.zip"),
                isRecognizedStravaExport: true
            ),
            securityScoped: false
        )
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap(scrollViews(in:))
    }

    /// Width SwiftUI lays `view` out at on one line.
    private func lineWidth<V: View>(of view: V) -> CGFloat {
        NSHostingView(rootView: view.fixedSize()).fittingSize.width
    }

    private func assertFits(
        _ text: String,
        lines maximumLines: Int,
        width: CGFloat,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard let lines = lineCount(text, width: width) else {
            Issue.record("\"\(text)\" has a word wider than \(width) pt", sourceLocation: sourceLocation)
            return
        }
        #expect(
            lines <= maximumLines,
            "\"\(text)\" needs \(lines) lines at \(width) pt",
            sourceLocation: sourceLocation
        )
    }

    /// Lines a table cell's text needs at `width` when it wraps only between
    /// words, or `nil` when a single word is wider than `width`.
    private func lineCount(_ text: String, width: CGFloat) -> Int? {
        let words = text.split(separator: " ").map(String.init)
        guard words.allSatisfy({ lineWidth(of: Text($0)) <= width }) else { return nil }
        var lines = 1
        var line = ""
        for word in words {
            let candidate = line.isEmpty ? word : line + " " + word
            if line.isEmpty || lineWidth(of: Text(candidate)) <= width {
                line = candidate
            } else {
                lines += 1
                line = word
            }
        }
        return lines
    }
}
