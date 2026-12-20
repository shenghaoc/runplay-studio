import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutVideoFramePlanTests {
    @Test func testPresetFrameCounts() throws {
        let policy = WorkoutVideoExportPolicy.production
        #expect(try policy.frameCount(for: .fifteenSeconds) == 450)
        #expect(try policy.frameCount(for: .thirtySeconds) == 900)
        #expect(try policy.frameCount(for: .sixtySeconds) == 1_800)

        // The second policy: one duration shows that its frame rate is used.
        #expect(try WorkoutVideoExportPolicy.unitTest.frameCount(for: .fifteenSeconds) == 150)
    }

    @Test func testFirstMidFinalSourceTimes() throws {
        let plan = try WorkoutVideoFramePlan(
            frameCount: 900,
            framesPerSecond: 30,
            sourceTotalElapsedSeconds: 3_600
        )
        #expect(abs(plan.sourceElapsedSeconds(atFrameIndex: 0) - 0) <= 1e-12)
        #expect(abs(plan.progress(atFrameIndex: 0) - 0) <= 1e-12)

        // 900 frames → indices 0...899; exact 50% is halfway between 449 and 450.
        let midProgress = plan.progress(atFrameIndex: 450)
        #expect(abs(midProgress - (450.0 / 899.0)) <= 1e-12)
        let mid = plan.sourceElapsedSeconds(atFrameIndex: 450)
        #expect(abs(mid - ((450.0 / 899.0) * 3_600)) <= 1e-9)

        #expect(
            abs(plan.sourceElapsedSeconds(atFrameIndex: 899) - 3_600) <= 1e-12
        )
        #expect(abs(plan.progress(atFrameIndex: 899) - 1) <= 1e-12)
    }

    @Test func testRejectsZeroAndNonFiniteDuration() {
        #expect(throws: (any Error).self) {
            try WorkoutVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                sourceTotalElapsedSeconds: 0
            )
        }
        #expect(throws: (any Error).self) {
            try WorkoutVideoFramePlan(
                frameCount: 30,
                framesPerSecond: 30,
                sourceTotalElapsedSeconds: .nan
            )
        }
    }

    @Test func testRejectsSingleFrameAndOverflow() {
        #expect(throws: (any Error).self) {
            try WorkoutVideoFramePlan.frameCount(
                durationSeconds: 1,
                framesPerSecond: 1,
                maximumFrameCount: 1_800
            )
        }
        #expect(throws: (any Error).self) {
            try WorkoutVideoFramePlan.frameCount(
                durationSeconds: 120,
                framesPerSecond: 30,
                maximumFrameCount: 1_800
            )
        }
        #expect(throws: (any Error).self) {
            try WorkoutVideoFramePlan.frameCount(
                durationSeconds: Int.max,
                framesPerSecond: 30,
                maximumFrameCount: Int.max
            )
        }
    }

    @Test func testPolicyValidationRequiresEvenDimensions() {
        let odd = WorkoutVideoExportPolicy(width: 1921, height: 1080)
        #expect(throws: (any Error).self) {
            try odd.validate()
        }
        #expect(throws: Never.self) {
            try WorkoutVideoExportPolicy.production.validate()
        }
    }

    @Test func testPresentationTimeValuesAreExactFrameIndices() throws {
        let plan = try WorkoutVideoFramePlan(
            frameCount: 30,
            framesPerSecond: 10,
            sourceTotalElapsedSeconds: 100
        )
        #expect(plan.presentationTimeValue(atFrameIndex: 0) == 0)
        #expect(plan.presentationTimeValue(atFrameIndex: 15) == 15)
        #expect(plan.presentationTimeValue(atFrameIndex: 29) == 29)
    }

    @Test func testOperationalErrorsDoNotExposeTemporaryPaths() {
        let path = "/private/tmp/runplay-video-secret.mp4"
        let errors: [WorkoutVideoExportError] = [
            .writerCreationFailed(path),
            .cannotStartWriting(path),
            .frameRenderingFailed(path),
            .frameAppendFailed(0, path),
            .finalizationFailed(path),
            .destinationWriteFailed(path),
        ]
        for error in errors {
            #expect(!error.localizedDescription.contains(path))
            #expect(!error.localizedDescription.contains("/private/tmp"))
        }
    }
}
