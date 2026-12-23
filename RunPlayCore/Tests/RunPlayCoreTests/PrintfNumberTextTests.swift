import Foundation
import Testing
@testable import RunPlayCore

/// The safe integer padding and the one `%.Nf` wrapper print exactly what
/// `String(format:)` printed at every call site they replaced.
@Suite struct PrintfNumberTextTests {
    private static let decimalRows: [(value: Int, width: Int)] =
        [Int.min, -1_000, -100, -10, -9, -5, -1, 0, 1, 5, 9, 10, 59, 99, 100, 12_345, Int.max]
            .flatMap { value in [0, 1, 2, 3, 8].map { (value, $0) } }

    @Test(arguments: PrintfNumberTextTests.decimalRows)
    func testZeroPaddedMatchesPrintfDecimal(value: Int, width: Int) {
        #expect(value.zeroPadded(toWidth: width) == String(format: "%0\(width)ld", value), "\(value) width \(width)")
    }

    private static let hexRows: [UInt32] = [0, 1, 0xF, 0x10, 0xAB, 0xFF, 0x811C_9DC5, 0xFFFF_FFFF]

    @Test(arguments: PrintfNumberTextTests.hexRows)
    func testZeroPaddedMatchesPrintfLowercaseHex(value: UInt32) {
        #expect(value.zeroPadded(toWidth: 8, radix: 16) == String(format: "%08x", value))
    }

    @Test(arguments: [UInt8(0), 0x0A, 0x7F, 0xFF])
    func testZeroPaddedByteMatchesPrintfLowercaseHex(byte: UInt8) {
        #expect(byte.zeroPadded(toWidth: 2, radix: 16) == String(format: "%02x", byte))
    }

    private static let fixedPointRows: [(value: Double, digits: Int)] =
        [0, -0.0, 0.125, 0.5, 1.5, 2.5, 2.675, 1.005, -3.14159, 1_234_567.891, 1e10, 9.995]
            .flatMap { value in (0...3).map { (value, $0) } }

    @Test(arguments: PrintfNumberTextTests.fixedPointRows)
    func testFixedPointTextMatchesPrintf(value: Double, digits: Int) {
        #expect(value.fixedPointText(fractionDigits: digits) == String(format: "%.\(digits)f", value))
    }
}
