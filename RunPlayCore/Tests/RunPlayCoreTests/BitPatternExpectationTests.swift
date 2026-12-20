import Testing

@Suite struct BitPatternExpectationTests {
    @Test func comparisonAcceptsMatchingNaNPayloads() {
        let double = Double(bitPattern: 0x7ff8_0000_0000_0001)
        expectEqualBits(double, double)
        let float = Float(bitPattern: 0x7fc0_0001)
        expectEqualBits(float, float)
    }
}
