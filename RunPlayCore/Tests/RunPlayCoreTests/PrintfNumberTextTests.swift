import Foundation
import Testing
@testable import RunPlayCore

/// The safe integer padding and the one `%.Nf` wrapper print exactly what
/// `String(format:)` printed at every call site they replaced.
@Suite struct PrintfNumberTextTests {
    @Test func testZeroPaddedMatchesPrintfDecimal() {
        for value in [Int.min, -1_000, -100, -10, -9, -5, -1, 0, 1, 5, 9, 10, 59, 99, 100, 12_345, Int.max] {
            for width in [0, 1, 2, 3, 8] {
                #expect(value.zeroPadded(toWidth: width) == String(format: "%0\(width)ld", value), "\(value) width \(width)")
            }
        }
    }

    @Test func testZeroPaddedMatchesPrintfLowercaseHex() {
        for value: UInt32 in [0, 1, 0xF, 0x10, 0xAB, 0xFF, 0x811C_9DC5, 0xFFFF_FFFF] {
            #expect(value.zeroPadded(toWidth: 8, radix: 16) == String(format: "%08x", value))
        }
        for byte: UInt8 in [0, 0x0A, 0x7F, 0xFF] {
            #expect(byte.zeroPadded(toWidth: 2, radix: 16) == String(format: "%02x", byte))
        }
    }

    @Test func testFixedPointTextMatchesPrintf() {
        let values: [Double] = [0, -0.0, 0.125, 0.5, 1.5, 2.5, 2.675, 1.005, -3.14159, 1_234_567.891, 1e10, 9.995]
        for value in values {
            for digits in 0...3 {
                #expect(value.fixedPointText(fractionDigits: digits) == String(format: "%.\(digits)f", value))
            }
        }
    }
}
