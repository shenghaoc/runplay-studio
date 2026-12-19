import XCTest
@testable import RunPlayCore

final class ComparisonVideoFramePlanTests: XCTestCase {
    func testPresetFrameCountsMatchSingleWorkoutContract() throws {
        // `make` passes the duration to the shared frame count. The count for
        // each preset is in WorkoutVideoFramePlanTests.testPresetFrameCounts.
        let policy = WorkoutVideoExportPolicy.production
        let duration = WorkoutVideoDuration.thirtySeconds
        let plan = try ComparisonVideoFramePlan.make(
            duration: duration,
            policy: policy,
            domainLength: 5_000,
            domain: .commonDistance
        )
        XCTAssertEqual(plan.frameCount, try policy.frameCount(for: duration))
        XCTAssertEqual(plan.framesPerSecond, 30)
        XCTAssertEqual(plan.outputDurationSeconds, Double(duration.seconds), accuracy: 1e-12)
    }

    func testFirstMidFinalDomainPositions() throws {
        let plan = try ComparisonVideoFramePlan(
            frameCount: 900,
            framesPerSecond: 30,
            domainLength: 5_000,
            domain: .commonDistance
        )
        XCTAssertEqual(plan.domainPosition(atFrameIndex: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(plan.progress(atFrameIndex: 0), 0, accuracy: 1e-12)

        let mid = plan.domainPosition(atFrameIndex: 450)
        XCTAssertEqual(mid, (450.0 / 899.0) * 5_000, accuracy: 1e-9)

        XCTAssertEqual(plan.domainPosition(atFrameIndex: 899), 5_000, accuracy: 1e-12)
        XCTAssertEqual(plan.progress(atFrameIndex: 899), 1, accuracy: 1e-12)
    }

    func testRejectsZeroAndNonFiniteDomain() {
        XCTAssertThrowsError(
            try ComparisonVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                domainLength: 0,
                domain: .commonDistance
            )
        )
        XCTAssertThrowsError(
            try ComparisonVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                domainLength: .nan,
                domain: .commonDistance
            )
        )
    }
}
