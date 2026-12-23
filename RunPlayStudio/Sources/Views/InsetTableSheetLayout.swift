import SwiftUI

/// The columns of an inset-style review table in a sheet, whose width follows
/// from the columns' widths.
protocol InsetTableColumnLayout: CaseIterable {
    /// Width the column starts at.
    var idealWidth: CGFloat { get }
    /// Narrowest width the user can drag the column to, or `nil` for a
    /// fixed-width column.
    var minimumWidth: CGFloat? { get }
}

extension InsetTableColumnLayout {
    /// Room for a vertical scrollbar that is always shown (System Settings >
    /// Appearance), which takes its width from the columns. SwiftUI does not
    /// report the scrollbar style, so the sheet always leaves the room.
    static var scrollbarAllowance: CGFloat { 17 }

    /// Width an inset-style table adds around its columns: 17 pt between
    /// neighbouring columns, and 16 pt at each outer edge (a 10 pt inset plus
    /// 6 pt of cell padding). Measured on macOS 27.
    static func chromeWidth(columnCount: Int) -> CGFloat {
        17 * CGFloat(max(columnCount - 1, 0)) + 2 * 16
    }

    /// Width that shows every column at its ideal width.
    static var idealSheetWidth: CGFloat {
        allCases.reduce(0) { $0 + $1.idealWidth }
            + chromeWidth(columnCount: allCases.count) + scrollbarAllowance
    }
}

/// Narrowest a review sheet can get. Everything outside its table fits this
/// width, so Cancel and Import stay on screen when the table does not fit.
let reviewSheetMinimumWidth: CGFloat = 640

/// A review-table label that wraps onto a second line, which makes its row
/// taller, where a longer locale or value does not fit the column.
struct WrappingTableLabel: View {
    let text: String

    var body: some View {
        Text(text).lineLimit(2)
    }
}

extension View {
    /// Opens a review sheet wide enough for every column of its table.
    /// SwiftUI keeps the sheet within the screen, but never below its minimum
    /// width, so the minimum does not depend on the columns; the table scrolls
    /// what does not fit.
    func reviewSheetSizing<Column: InsetTableColumnLayout>(for columns: Column.Type) -> some View {
        frame(
            minWidth: reviewSheetMinimumWidth,
            idealWidth: columns.idealSheetWidth,
            maxWidth: .infinity,
            minHeight: 480,
            idealHeight: 480,
            maxHeight: .infinity
        )
        .presentationSizing(.fitted)
    }
}
