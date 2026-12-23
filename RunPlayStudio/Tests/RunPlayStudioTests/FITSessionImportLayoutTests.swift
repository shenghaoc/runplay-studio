import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The multi-session FIT review table must fit its sheet, and its widest
/// labels must fit their columns.
///
/// Regression context: the sheet declared a 940 pt minimum width of its own
/// while its nine columns needed 996 pt, so the table was laid out wider than
/// the sheet and the Status column was clipped at the sheet's edge
/// ("Unsupported sp"). The Sport column cut "Wheelchair push run" and
/// "Wheelchair push walk" to the same "Wheelchai…", and the Date column cut
/// "Sep 8, 2021 at 10:03 AM" and "2021年9月8日 上午10:03".
@Suite struct FITSessionImportLayoutTests {

    private typealias Column = FITSessionTableColumn

    // MARK: - Width arithmetic

    @Test(arguments: Column.allCases)
    private func testNoColumnStartsNarrowerThanItsMinimum(column: Column) {
        #expect((column.minimumWidth ?? column.idealWidth) <= column.idealWidth, "\(column)")
    }

    // MARK: - Sheet size

    /// The sheet opens wide enough for every column at its ideal width.
    @Test func testSheetOpensAtItsColumnsWidth() {
        let sheet = sheet(makeSession((0..<48).map { candidate(index: $0) }))
        #expect(abs(layoutSize(of: sheet).width - Column.idealSheetWidth) <= 0.5)
    }

    /// On a screen narrower than the columns, the sheet shrinks with it and
    /// Cancel and Import still fit; only the table is cut, and it scrolls.
    @Test func testButtonsStayReachableOnANarrowScreen() {
        let sheet = sheet(makeSession((0..<48).map { candidate(index: $0) }))
        #expect(reviewSheetMinimumWidth < Column.idealSheetWidth)
        #expect(abs(layoutSize(of: sheet, width: 1, height: 1).width - reviewSheetMinimumWidth) <= 0.5)
        #expect(layoutSize(of: sheet.header.fixedSize()).width <= reviewSheetMinimumWidth)
        #expect(layoutSize(of: sheet.summaryBar.fixedSize()).width <= reviewSheetMinimumWidth)
        #expect(layoutSize(of: sheet.selectionBar.fixedSize()).width <= reviewSheetMinimumWidth)
        #expect(layoutSize(of: sheet.reviewFooter.fixedSize()).width <= reviewSheetMinimumWidth)
    }

    /// The ideal width covers the columns, the space the table adds around
    /// them and an always-shown scrollbar.
    @Test func testIdealWidthLeavesRoomAroundTheColumns() {
        let columns = Column.allCases.reduce(0) { $0 + $1.idealWidth }
        #expect(Column.idealSheetWidth == columns + 185)
    }

    // MARK: - Row height

    /// A row is as tall as its tallest cell, so a label that wraps must need
    /// more height at its column's width instead of being cut to one line.
    @Test func testAWrappedLabelMakesItsRowTaller() {
        assertRowGrows(from: "Running", to: "Stand-up paddleboarding", column: .sport)
        assertRowGrows(from: FITSessionCandidateStatus.ready.userFacingSummary, to: FITSessionCandidateStatus.invalidBoundaries.userFacingSummary, column: .status)
    }

    private func assertRowGrows(
        from short: String,
        to long: String,
        column: Column,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        func height(_ text: String) -> CGFloat {
            layoutSize(of: WrappingTableLabel(text: text), width: column.idealWidth).height
        }
        #expect(height(long) > height(short), "\(column): \(long)", sourceLocation: sourceLocation)
    }

    // MARK: - Labels

    /// The widest date in each supported language's region fits on one line:
    /// a two-digit month, day and hour.
    @Test func testWidestDatesFitOnOneLine() throws {
        let timeZone = try #require(TimeZone(identifier: "UTC"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for identifier in ["en_US", "zh_CN", "zh_TW"] {
            var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
            style.locale = Locale(identifier: identifier)
            style.timeZone = timeZone
            for month in 1...12 {
                let date = try #require(
                    calendar.date(from: DateComponents(year: 2021, month: month, day: 28, hour: 10, minute: 3))
                )
                let text = date.formatted(style)
                let width = lineWidth(of: Text(text).font(AppDesign.Typography.compactLabel).monospacedDigit())
                #expect(width <= Column.date.idealWidth, "\(identifier): \(text)")
            }
        }
    }

    /// A long sport name wraps onto two lines between words, never through
    /// one. These are the widest names, including the full FIT profile's
    /// wheelchair and stand-up paddleboarding sports.
    @Test func testWidestSportNamesWrapBetweenWordsOntoTwoLines() {
        let names = [
            "Unrecognised",
            "Cross-country skiing",
            "Wheelchair push run",
            "Wheelchair push walk",
            "Stand-up paddleboarding",
        ]
        for name in names {
            assertFits(name, lines: 2, width: Column.sport.idealWidth)
        }
    }

    @Test func testEveryStatusFitsTwoLinesAndUnsupportedSportFitsOne() {
        for status in FITSessionCandidateStatus.allCases {
            assertFits(status.userFacingSummary, lines: 2, width: Column.status.idealWidth)
        }
        assertFits(
            FITSessionCandidateStatus.unsupportedSport.userFacingSummary,
            lines: 1,
            width: Column.status.idealWidth
        )
    }

    // MARK: - Helpers

    private func sheet(
        _ session: FITSessionImportSession
    ) -> FITSessionImportView {
        FITSessionImportView(
            session: session,
            onImport: {},
            onCancel: {},
            onDone: {},
            onViewImported: {},
            onOpenAllRuns: {}
        )
    }

    private func candidate(
        index: Int,
        sport: String = "Running",
        status: FITSessionCandidateStatus = .ready
    ) -> FITSessionDescriptor {
        FITSessionDescriptor(
            sourceIndex: index,
            startDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 3_600),
            sport: .running,
            sportDescription: sport,
            elapsedSeconds: 1_800,
            reportedDistanceMeters: 5_000,
            gpsRecordCount: 1_800,
            recordedLapCount: 5,
            status: status,
            isSelectedByDefault: status.isImportableByDefault,
            providerActivityID: "layout-\(index)",
            displayName: "Layout — Run \(index + 1)"
        )
    }

    private func makeSession(_ candidates: [FITSessionDescriptor]) -> FITSessionImportSession {
        return FITSessionImportSession(
            fileURL: URL(fileURLWithPath: "/tmp/layout.fit"),
            scanResult: FITSessionScanResult(routing: .review, fileName: "layout.fit", candidates: candidates),
            securityScoped: false
        )
    }

    /// Width SwiftUI lays `view` out at on one line.
    private func lineWidth<V: View>(of view: V) -> CGFloat {
        layoutSize(of: view.fixedSize()).width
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
