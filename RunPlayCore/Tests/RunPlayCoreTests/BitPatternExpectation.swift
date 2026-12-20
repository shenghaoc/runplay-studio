import Testing

func expectEqualBits(_ actual: Double, _ expected: Double, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(actual.bitPattern == expected.bitPattern, sourceLocation: sourceLocation)
}

func expectEqualBits(_ actual: Float, _ expected: Float, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(actual.bitPattern == expected.bitPattern, sourceLocation: sourceLocation)
}
