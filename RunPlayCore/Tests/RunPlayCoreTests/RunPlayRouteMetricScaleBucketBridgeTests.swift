import Foundation
import XCTest
@testable import RunPlayCore

final class RunPlayRouteMetricScaleBucketBridgeTests: XCTestCase {
    func testEmptyInput() throws {
        let result = try bridge(metrics: [], weights: [])
        XCTAssertNil(result.scale)
        XCTAssertTrue(result.assignments.isEmpty)
        XCTAssertEqual(result.validCoverageDistanceMeters, 0)
        XCTAssertEqual(result.validIntervalCount, 0)
        XCTAssertEqual(result.noDataIntervalCount, 0)
    }

    /// One invalid input per call.
    func testInputContractAndPolicyErrors() {
        // Count mismatch: one metric and no weight.
        XCTAssertThrowsError(try bridge(metrics: [1], weights: [])) {
            XCTAssertEqual($0 as? RunPlayRouteMetricScaleBucketBridgeError, .invalidInputContract)
        }
        // Negative weight.
        XCTAssertThrowsError(try bridge(metrics: [1], weights: [-1])) {
            XCTAssertEqual($0 as? RunPlayRouteMetricScaleBucketBridgeError, .invalidInputContract)
        }
        // NaN weight.
        XCTAssertThrowsError(try bridge(metrics: [1], weights: [.nan])) {
            XCTAssertEqual($0 as? RunPlayRouteMetricScaleBucketBridgeError, .invalidInputContract)
        }
        // Negative minimum valid count.
        XCTAssertThrowsError(try bridge(metrics: [1], weights: [1], minimumValid: -1)) {
            XCTAssertEqual($0 as? RunPlayRouteMetricScaleBucketBridgeError, .invalidPolicy)
        }
    }

    /// Positive infinity is a legal weight: valid for coverage, not
    /// quantile-eligible.
    func testPositiveInfiniteWeightAccepted() throws {
        let infiniteWeight = try bridge(metrics: [1, 2], weights: [.infinity, 1])
        XCTAssertNotNil(infiniteWeight.scale)
        XCTAssertEqual(infiniteWeight.validIntervalCount, 2)
        XCTAssertTrue(infiniteWeight.validCoverageDistanceMeters.isInfinite)
    }

    func testNegativeZeroWeightAcceptedAndEchoed() throws {
        let result = try bridge(metrics: [5, 10], weights: [-0.0, 1.0])
        XCTAssertEqual(result.validIntervalCount, 1)
        XCTAssertEqual(result.validCoverageDistanceMeters, 1)
        XCTAssertEqual(result.scale?.lowerBound, 10)
        XCTAssertEqual(result.assignments[0].bucketIndex, 3)
        XCTAssertEqual(result.assignments[1].bucketIndex, 3)
    }

    func testCancellationAtEveryBridgePhase() {
        let metrics: [Double?] = Array(repeating: 4, count: 10)
        let weights = Array(repeating: 1.0, count: 10)
        // With ten intervals and a stride of 2, checks 2-6 are in the
        // conversion loop and checks 9-13 in the projection loop.
        let phases: [(label: String, targetCall: Int)] = [
            ("before conversion", 1),
            ("conversion loop", 3),
            ("before the engine call", 7),
            ("after the engine call", 8),
            ("projection loop", 10),
        ]
        for (label, targetCall) in phases {
            let probe = CancellationProbe(cancelAtCall: targetCall)
            XCTAssertThrowsError(try bridge(
                metrics: metrics,
                weights: weights,
                stride: 2,
                isCancelled: { probe.isCancelled() }
            ), "\(label): cancellation call \(targetCall)") { error in
                XCTAssertTrue(error is CancellationError)
            }
        }
    }

    private func bridge(
        metrics: [Double?],
        weights: [Double],
        lower: Double = 0,
        upper: Double = 1,
        minimumSpan: Double = 0,
        minimumValid: Int = 1,
        bucketCount: Int = 7,
        stride: Int = 512,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> RunPlayRouteMetricScaleBucketResult {
        try RunPlayRouteMetricScaleBucketBridge.assign(
            metricValues: metrics,
            weightsMeters: weights,
            lowerQuantile: lower,
            upperQuantile: upper,
            minimumScaleSpan: minimumSpan,
            minimumValidIntervalCount: minimumValid,
            bucketCount: bucketCount,
            cancellationCheckStride: stride,
            isCancelled: isCancelled
        )
    }
}

private final class CancellationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelAtCall: Int
    private var callCount = 0

    init(cancelAtCall: Int) {
        self.cancelAtCall = cancelAtCall
    }

    func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        callCount += 1
        return callCount == cancelAtCall
    }
}
