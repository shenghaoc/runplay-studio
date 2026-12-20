import Testing

/// Checks the deterministic test-input helpers in `SplitMix64.swift`.
@Suite struct SplitMix64Tests {
    @Test func splitMix64SeedZero() {
        var random = SplitMix64(seed: 0)
        #expect(random.next() == 0xe220_a839_7b1d_cdaf)
        #expect(random.next() == 0x6e78_9e6a_a1b9_65f4)
        #expect(random.next() == 0x06c4_5d18_8009_454f)
    }

    @Test func comparisonAcceptsMatchingNaNPayloads() {
        let double = Double(bitPattern: 0x7ff8_0000_0000_0001)
        expectEqualBits(double, double)
        let float = Float(bitPattern: 0x7fc0_0001)
        expectEqualBits(float, float)
    }
}
