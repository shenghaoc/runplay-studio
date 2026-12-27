import AppKit

/// Width of a string in a font, for sizing the Splits table's columns to what
/// they show. A `Table` column keeps the width it is given at first layout, and
/// no one set of widths fits that table's headers and values in every language
/// at the default window size.
enum TextMeasure {
    /// Width of `string` in `font`, rounded up to a whole point.
    static func width(of string: String, font: NSFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The widest of `strings`.
    static func widest(of strings: [String], font: NSFont) -> CGFloat {
        strings.map { width(of: $0, font: font) }.max() ?? 0
    }
}
