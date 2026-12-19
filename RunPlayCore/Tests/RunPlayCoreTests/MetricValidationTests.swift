import XCTest
@testable import RunPlayCore

final class MetricValidationTests: XCTestCase {

    // MARK: - isValidHeartRate

    func testValidHeartRateLowerBound() {
        XCTAssertTrue(MetricValidation.isValidHeartRate(30))
    }

    func testValidHeartRateUpperBound() {
        XCTAssertTrue(MetricValidation.isValidHeartRate(230))
    }

    func testInvalidHeartRateJustBelowRange() {
        XCTAssertFalse(MetricValidation.isValidHeartRate(29.9))
    }

    func testInvalidHeartRateJustAboveRange() {
        XCTAssertFalse(MetricValidation.isValidHeartRate(230.1))
    }

    func testInvalidHeartRateNaN() {
        XCTAssertFalse(MetricValidation.isValidHeartRate(.nan))
    }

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
