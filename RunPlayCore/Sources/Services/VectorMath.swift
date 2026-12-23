import Accelerate

extension vDSP {
    /// The running totals of `values`, starting at 0: element `n` is the sum
    /// of the first `n` values, so a range's sum is one subtraction.
    static func prefixSums(_ values: [Double]) -> [Double] {
        // `.runningSum` starts its output at 0 and skips the first input.
        integrate([0] + values, using: .runningSum)
    }

    /// The lowest and highest value, or nil without values, where vDSP alone
    /// would answer infinity. Leave NaN out: vDSP does not define its result.
    public static func bounds(_ values: [Double]) -> (minimum: Double, maximum: Double)? {
        values.isEmpty ? nil : (minimum(values), maximum(values))
    }
}
