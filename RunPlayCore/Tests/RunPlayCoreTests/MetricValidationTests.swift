import Testing
import XCTest
@testable import RunPlayCore

final class MetricValidationTests: XCTestCase {

    // MARK: - isValidCadence

    func testCadenceValidationAcceptsSupportedRange() {
        XCTAssertTrue(MetricValidation.isValidCadence(0))
        XCTAssertTrue(MetricValidation.isValidCadence(300))
    }

    func testCadenceValidationRejectsMalformedValues() {
        XCTAssertFalse(MetricValidation.isValidCadence(-1))
        XCTAssertFalse(MetricValidation.isValidCadence(301))
        XCTAssertFalse(MetricValidation.isValidCadence(.nan))
    }
}

@Suite struct MetricValidationCaseTests {
    @Test(arguments: [
        ("testValidHeartRateLowerBound", 30, true),
        ("testValidHeartRateUpperBound", 230, true),
        ("testInvalidHeartRateJustBelowRange", 29.9, false),
        ("testInvalidHeartRateJustAboveRange", 230.1, false),
        ("testInvalidHeartRateNaN", Double.nan, false),
    ] as [(String, Double, Bool)])
    func heartRateValidationRange(_ name: String, _ bpm: Double, _ isValid: Bool) {
        #expect(MetricValidation.isValidHeartRate(bpm) == isValid)
    }
}
