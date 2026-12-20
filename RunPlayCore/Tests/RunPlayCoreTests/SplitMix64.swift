import Testing

/// Deterministic pseudo-random test inputs, never wall-clock or system randomness.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }

    /// Uniform in `range`.
    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }

    /// Uniform fixture jitter in `-magnitude ... magnitude`, from the top
    /// 53 bits of the next value.
    mutating func symmetric(_ magnitude: Double) -> Double {
        let unit = Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
        return (unit * 2 - 1) * magnitude
    }
}

func expectEqualBits(_ actual: Double, _ expected: Double, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(actual.bitPattern == expected.bitPattern, sourceLocation: sourceLocation)
}

func expectEqualBits(_ actual: Float, _ expected: Float, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(actual.bitPattern == expected.bitPattern, sourceLocation: sourceLocation)
}
