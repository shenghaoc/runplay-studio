import CoreGraphics
import CoreText
import Foundation

/// Width of a string in a font, for sizing the Splits table's columns to what
/// they show. A `Table` column keeps the width it is given at first layout, and
/// no one set of widths fits that table's headers and values in every language
/// at the default window size. CoreText measures the same system fonts without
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
}
