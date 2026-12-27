import Foundation
import Testing
@testable import RunPlayCore

@Suite struct MetricValidationTests {

    // MARK: - isValidCadence

    @Test func testCadenceValidationAcceptsSupportedRange() {
        #expect(MetricValidation.isValidCadence(0))
        #expect(MetricValidation.isValidCadence(300))
    }

    @Test func testCadenceValidationRejectsMalformedValues() {
        #expect(!MetricValidation.isValidCadence(-1))
        #expect(!MetricValidation.isValidCadence(301))
        #expect(!MetricValidation.isValidCadence(.nan))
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

    @Test(arguments: [(0, true), (120, true), (200, true), (200.1, false), (-0.1, false), (.nan, false)]
        as [(Double, Bool)])
    func verticalOscillationValidationRange(_ millimeters: Double, _ isValid: Bool) {
        #expect(MetricValidation.isValidVerticalOscillation(millimeters) == isValid)
    }
}
