import Accelerate
import Testing
@testable import RunPlayCore

@Suite struct VectorMathTests {
    @Test func testPrefixSumsStartAtZeroAndCoverEveryValue() {
        #expect(vDSP.prefixSums([2, -1, 4]) == [0, 2, 1, 5])
        #expect(vDSP.prefixSums([]) == [0])
    }

    /// vDSP alone answers infinity for no values, which would reach a chart axis.
    @Test func testBoundsAreNilWithoutValues() throws {
        let bounds = try #require(vDSP.bounds([3, -2, 7]))
        #expect(bounds == (-2, 7))
        #expect(vDSP.bounds([]) == nil)
    }
}
