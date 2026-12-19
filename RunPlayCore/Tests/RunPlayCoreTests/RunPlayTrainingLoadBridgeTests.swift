import Foundation
import XCTest
@testable import RunPlayCore

final class RunPlayTrainingLoadBridgeTests: XCTestCase {
    private static let zones: [Double] = [0, 100, 120, 140, 160]

    private func bridge(
        rates: [Double?],
        weights: [Double],
        resting: Double = 50,
        maximum: Double = 150,
        multiplier: Double = 0.64,
        exponent: Double = 1.92,
        zones: [Double] = RunPlayTrainingLoadBridgeTests.zones,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RunPlayTrainingLoadResult {
        try RunPlayTrainingLoadBridge.compute(
            heartRatesBPM: rates,
            weightsSeconds: weights,
            restingHeartRateBPM: resting,
            maximumHeartRateBPM: maximum,
            coefficientMultiplier: multiplier,
            coefficientExponent: exponent,
            zoneLowerBoundsBPM: zones,
            cancellationCheckStride: 1,
            isCancelled: isCancelled
        )
    }

    func testMixedIntervalsAndGapParity() throws {
        let result = try bridge(rates: [100, nil, 130], weights: [600, 120, 600])
        XCTAssertEqual(result.totalIntervalCount, 3)
        XCTAssertEqual(result.validIntervalCount, 2)
        XCTAssertEqual(result.coveredSeconds, 1_320)
        XCTAssertEqual(result.validHeartRateSeconds, 1_200)
        XCTAssertEqual(try XCTUnwrap(result.meanHeartRateBPM), 115, accuracy: 1e-12)
        XCTAssertEqual(result.zoneSeconds, [0, 600, 600, 0, 0])

        let easy = 10 * 0.5 * 0.64 * exp(1.92 * 0.5)
        let hard = 10 * 0.8 * 0.64 * exp(1.92 * 0.8)
        XCTAssertEqual(result.totalTRIMP, easy + hard, accuracy: 1e-12)
    }

    func testEmptyInput() throws {
        let result = try bridge(rates: [], weights: [])
        XCTAssertEqual(result.totalTRIMP, 0)
        XCTAssertNil(result.meanHeartRateBPM)
        XCTAssertTrue(result.zoneSeconds.allSatisfy { $0 == 0 })
        XCTAssertEqual(result.totalIntervalCount, 0)
    }

    /// One invalid input per row; each row fails a different adapter guard.
    func testInputContractErrors() throws {
        let rows: [(label: String, rates: [Double?], weights: [Double])] = [
            ("rate and weight counts differ", [100], []),
            ("negative weight", [100], [-1]),
            ("non-finite weight", [100], [.nan]),
            ("non-finite heart rate", [.nan], [60]),
            ("boundary: heart rate 0 is not positive", [0], [60]),
        ]
        for row in rows {
            XCTAssertThrowsError(try bridge(rates: row.rates, weights: row.weights), row.label) {
                XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidInputContract, row.label)
            }
        }
    }

    /// One invalid policy value per case; each fails a different clause of
    /// the adapter's policy validation.
    func testPolicyErrors() throws {
        // Boundary: resting heart rate 0 is not positive.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], resting: 0)) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Maximum heart rate (150) not above the resting heart rate.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], resting: 160)) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Non-finite maximum heart rate.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], maximum: .nan)) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Boundary: coefficient multiplier 0 is not positive.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], multiplier: 0)) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Boundary: coefficient exponent 0 is not positive.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], exponent: 0)) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Boundary: two equal zone bounds are not ascending.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], zones: [0, 100, 100, 140, 160])) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
        // Boundary: four zone bounds, one below the required five.
        XCTAssertThrowsError(try bridge(rates: [100], weights: [60], zones: [0, 100, 120, 140])) {
            XCTAssertEqual($0 as? RunPlayTrainingLoadBridgeError, .invalidPolicy)
        }
    }

    func testCancellationBeforeConversionThrows() {
        XCTAssertThrowsError(
            try bridge(rates: [100, 100], weights: [60, 60], isCancelled: { true })
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }
}
