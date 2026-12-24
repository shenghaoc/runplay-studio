import CoreGraphics
import CoreText
import Foundation

/// Width of a string in a font, for sizing a column or control to what it shows
/// instead of to a number picked for English.
///
/// Used where SwiftUI cannot size to content by itself: a `Table` column keeps
/// the width it is given at first layout, so a width chosen for "Sep 28" clips
/// "2026年6月25日 下午3:49". CoreText measures the same system fonts without
/// AppKit.
enum TextMeasure {
    /// The macOS system UI font at its standard size, 13 pt.
    static let systemFont: CTFont = {
        guard let font = CTFontCreateUIFontForLanguage(.system, 13, nil) else {
            fatalError("The system UI font is unavailable")
        }
        return font
    }()

    /// The system UI font with monospaced digits.
    static let monospacedDigitSystemFont: CTFont = {
        let features: [[CFString: Any]] = [[
            kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
            kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector,
        ]]
        let descriptor = CTFontDescriptorCreateWithAttributes([
            kCTFontFeatureSettingsAttribute: features,
        ] as CFDictionary)
        return CTFontCreateCopyWithAttributes(systemFont, 13, nil, descriptor)
    }()

    /// Typographic width of `string` in `font`, rounded up to a whole point.
    static func width(of string: String, font: CTFont) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: string, attributes: attributes)
        )
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    /// The widest of `strings`.
    static func widest(of strings: [String], font: CTFont) -> CGFloat {
        strings.map { width(of: $0, font: font) }.max() ?? 0
    }

    /// Width a table column needs for its header and its widest cell, with room
    /// for an `accessory` (an icon and its spacing) drawn beside the cell text.
    static func columnWidth(
        header: String, cells: [String], accessory: CGFloat = 0, minimum: CGFloat = 30
    ) -> CGFloat {
        let headerWidth = width(of: header, font: SplitTableColumnWidths.headerFont) + SplitTableColumnWidths.headerPadding
        let cellWidth = widest(of: cells, font: SplitTableColumnWidths.cellFont) + accessory + SplitTableColumnWidths.cellPadding
        return max(minimum, headerWidth, cellWidth)
    }
}
