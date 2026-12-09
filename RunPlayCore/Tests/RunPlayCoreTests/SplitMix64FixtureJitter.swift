import RunPlayEngineTestSupport

extension SplitMix64 {
    /// Uniform fixture jitter in `-magnitude ... magnitude`, from the top
    /// 53 bits of the next value.
    mutating func symmetric(_ magnitude: Double) -> Double {
        let unit = Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
        return (unit * 2 - 1) * magnitude
    }
}
