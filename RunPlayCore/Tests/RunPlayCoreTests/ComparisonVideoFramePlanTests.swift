import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ComparisonVideoFramePlanTests {
    @Test func testPresetFrameCountsMatchSingleWorkoutContract() throws {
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
        #expect(try plan.frameCount == policy.frameCount(for: duration))
        #expect(plan.framesPerSecond == 30)
        #expect(abs(plan.outputDurationSeconds - Double(duration.seconds)) <= 1e-12)
    }

    @Test func testFirstMidFinalDomainPositions() throws {
        let plan = try ComparisonVideoFramePlan(
            frameCount: 900,
            framesPerSecond: 30,
            domainLength: 5_000,
            domain: .commonDistance
        )
        #expect(abs(plan.domainPosition(atFrameIndex: 0) - 0) <= 1e-12)
        #expect(abs(plan.progress(atFrameIndex: 0) - 0) <= 1e-12)

        let mid = plan.domainPosition(atFrameIndex: 450)
        #expect(abs(mid - ((450.0 / 899.0) * 5_000)) <= 1e-9)

        #expect(abs(plan.domainPosition(atFrameIndex: 899) - 5_000) <= 1e-12)
        #expect(abs(plan.progress(atFrameIndex: 899) - 1) <= 1e-12)
    }

    @Test func testRejectsZeroAndNonFiniteDomain() {
        #expect(throws: (any Error).self) {
            try ComparisonVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                domainLength: 0,
                domain: .commonDistance
            )
        }
        #expect(throws: (any Error).self) {
            try ComparisonVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                domainLength: .nan,
                domain: .commonDistance
            )
        }
    }
}
