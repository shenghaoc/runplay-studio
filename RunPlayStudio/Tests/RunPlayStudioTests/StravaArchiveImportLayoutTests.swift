import SwiftUI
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
        #expect(layoutSize(of: sheet.filterBar.fixedSize()).width <= reviewSheetMinimumWidth)
        #expect(layoutSize(of: sheet.reviewFooter.fixedSize()).width <= reviewSheetMinimumWidth)
    }

    /// The ideal width covers the columns, the space the table adds around
    /// them and an always-shown scrollbar.
    @Test func testIdealWidthLeavesRoomAroundTheColumns() {
        let columns = Column.allCases.reduce(0) { $0 + $1.idealWidth }
        #expect(Column.idealSheetWidth == columns + 134)
    }

    // MARK: - Row height

    /// A row is as tall as its tallest cell, so a label that wraps must need
    /// more height at its column's width instead of being cut to one line.
    @Test func testAWrappedLabelMakesItsRowTaller() {
        assertRowGrows(from: "Run", to: "Mountain Bike Ride", column: .type)
        assertRowGrows(from: WorkoutArchiveCandidateStatus.ready.userFacingSummary, to: WorkoutArchiveCandidateStatus.providerConflict.userFacingSummary, column: .status)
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
        _ session: ArchiveImportSession
    ) -> StravaArchiveImportView {
        StravaArchiveImportView(
            session: session,
            onImport: {},
            onCancel: {},
            onDone: {},
            onViewImported: {},
            onOpenHeatmap: {}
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
