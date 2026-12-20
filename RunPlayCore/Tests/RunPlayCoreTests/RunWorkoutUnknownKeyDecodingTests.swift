import Foundation
import Testing
@testable import RunPlayCore

/// Old library snapshots may still carry retired training-load keys. The model
/// has no legacy decode paths: unknown keys must simply be ignored, and a
/// re-encode must not write them back.
@Suite struct RunWorkoutUnknownKeyDecodingTests {
    @Test func testRetiredTrainingLoadKeysAreIgnoredOnDecodeAndDroppedOnEncode() throws {
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "Legacy Snapshot"),
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        )
        let encoded = try JSONEncoder().encode(workout)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object["trainingLoad"] = [
            "kind": "estimated",
            "banisterTRIMP": 42.0,
            "validHeartRateSeconds": 0.0,
            "coveredActiveSeconds": 1_500.0,
            "profile": ["restingHeartRateBPM": 60.0],
        ]
        object["athleteProfile"] = ["restingHeartRateBPM": 60.0, "birthYear": 1986]
        let legacyData = try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys]
        )

        let decoded = try JSONDecoder().decode(RunWorkout.self, from: legacyData)
        #expect(decoded.id == workout.id)
        #expect(decoded.metadata.name == "Legacy Snapshot")
        #expect(decoded.summary.totalDistanceMeters == 5_000)

        let reencoded = try JSONEncoder().encode(decoded)
        let text = try #require(String(data: reencoded, encoding: .utf8))
        #expect(!text.contains("trainingLoad"))
        #expect(!text.contains("athleteProfile"))
    }
}
