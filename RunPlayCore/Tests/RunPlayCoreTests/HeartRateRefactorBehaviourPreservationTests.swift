import Foundation
import Testing
@testable import RunPlayCore

/// A run saved before the standalone heart-rate series existed still loads and
/// saves without the new key.
@Suite struct HeartRateRefactorBehaviourPreservationTests {
    private func point(
        elapsed: Double,
        rate: Double?,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + elapsed),
            latitude: 37,
            longitude: -122,
            altitudeMeters: 100,
            distanceFromStartMeters: 3 * elapsed,
            elapsedSeconds: elapsed,
            heartRateBPM: rate,
            routeSegmentIndex: segment
        )
    }

    // MARK: - Snapshot bytes

    /// A workout without a standalone series writes no `heartRateSeries` key, and
    /// its snapshot re-encodes byte for byte: an absent key decodes to nil, and
    /// nil is omitted on encode.
    @Test func testLegacySnapshotReEncodesWithoutTheNewKey() throws {
        let points = [
            point(elapsed: 0, rate: 120),
            point(elapsed: 30, rate: 128),
        ]
        let workout = RunWorkout(
            metadata: WorkoutMetadata(name: "legacy"),
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 90, totalElapsedSeconds: 30)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        let first = try encoder.encode(workout)
        let text = try #require(String(data: first, encoding: .utf8))
        #expect(
            !text.contains("heartRateSeries"),
            "a workout with no standalone series must not emit the key"
        )

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RunWorkout.self, from: first)
        let second = try encoder.encode(decoded)

        #expect(first == second, "legacy bytes are not stable across a decode/encode round trip")
    }
}
