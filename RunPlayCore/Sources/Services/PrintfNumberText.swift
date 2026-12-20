import Foundation

extension BinaryInteger {
    /// The integer in `radix`, zero-padded to `width` characters as C's `%0*d`
    /// and `%0*x` print it: a minus sign counts toward the width, and digits
    /// above nine are lowercase.
    package func zeroPadded(toWidth width: Int, radix: Int = 10) -> String {
        let digits = String(magnitude, radix: radix)
        let sign = self < 0 ? "-" : ""
        return sign + String(repeating: "0", count: max(0, width - sign.count - digits.count)) + digits
    }
}

extension Double {
    /// The value with `fractionDigits` digits after a "." as C's `%.Nf` prints
    /// it: locale-invariant, no grouping, and rounded from the exact binary value.
    package func fixedPointText(fractionDigits: Int) -> String {
        // C-variadic String(format:); no safe API reproduces printf's exact %.Nf rounding.
        unsafe String(format: "%.\(fractionDigits)f", self)
    }
}
