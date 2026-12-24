import Foundation
import Testing
@testable import RunPlayCore

/// Proves the heart-rate single-accessor refactor changes no computed value for
/// any existing workout.
///
/// The goldens in `HeartRateRefactorGoldens.swift` were captured at commit
/// `1ac05da`, before the refactor, by running these exact fixtures through the
/// same public entry points used here. This suite is therefore expected to pass
/// **both** before and after the refactor; a failure after it means a value
/// moved, which is the whole thing this layer must not do.
///
/// That is a stronger claim than "the new tests pass". The refactor swaps the
/// route-point loops in the summary pass and the timeline's distance-range
/// average for reads through one accessor. Each of those is a place a subtle
/// change — a different validation range, a dropped boundary sample, an
/// altered accumulation order — would silently shift a number. Pinning the
/// outputs is what makes the swap reviewable as behaviour-preserving rather
/// than as plausible.
///
/// Fixtures are chosen to cover the paths the refactor touches:
/// - A: steady measured run, the simplest accumulation.
/// - B: a segment boundary and nil readings across two segments.
/// - C: no heart rate at all, so the summary stays nil.
/// - D: out-of-range, zero and duplicate-elapsed readings, pinning the
///   validation range and the duplicate-time handling.
/// - E: measured path with a recording gap across two segments.
/// - F: measured path with nil readings interspersed among valid ones.
/// - G: a varied heart-rate distribution for the summary and timeline.
///
/// Averages are weighted by time since then. That moved only the averages of F
/// and G, whose goldens hold the new values.
@Suite struct HeartRateRefactorBehaviourPreservationTests {
    private static let fixtureNames = ["A", "B", "C", "D", "E", "F", "G"]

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

    /// The seven fixtures, keyed by the names the goldens use.
    private func fixtures() -> [(String, [RoutePoint])] {
        var a: [RoutePoint] = []
        for index in 0...40 {
            a.append(point(elapsed: Double(index) * 30, rate: 100))
        }

        let b = [
            point(elapsed: 0, rate: 100),
            point(elapsed: 600, rate: nil),
            point(elapsed: 1_200, rate: 120, segment: 0),
            point(elapsed: 3_000, rate: 130, segment: 1),
            point(elapsed: 3_600, rate: nil, segment: 1),
            point(elapsed: 4_200, rate: 140, segment: 1),
        ]

        var c: [RoutePoint] = []
        for index in 0...9 {
            c.append(point(elapsed: Double(index) * 60, rate: nil))
        }

        let d = [
            point(elapsed: 0, rate: 10),
            point(elapsed: 60, rate: 500),
            point(elapsed: 120, rate: 145.5),
            point(elapsed: 180, rate: 0),
            point(elapsed: 240, rate: 152.25),
            // Same elapsed time, same segment: a duplicate instant without a
            // segment boundary, exercising the timeline's duplicate handling.
            point(elapsed: 240, rate: 160),
            point(elapsed: 300, rate: 88, segment: 1),
        ]

        var e: [RoutePoint] = []
        for index in 0...19 {
            e.append(point(elapsed: Double(index) * 30, rate: 140, segment: 0))
        }
        for index in 20...39 {
            e.append(point(elapsed: 1_800 + Double(index - 20) * 30, rate: 155, segment: 1))
        }

        var f: [RoutePoint] = []
        for index in 0...39 {
            let rate: Double? = (index % 5 == 3) ? nil : 130 + Double(index % 7)
            f.append(point(elapsed: Double(index) * 30, rate: rate))
        }

        // Each rate is held for two samples, giving the summary and timeline a
        // varied but deterministic heart-rate distribution to pin.
        let gRates: [Double] = [85, 95, 110, 125, 140]
        var g: [RoutePoint] = []
        for index in 0...39 {
            g.append(point(elapsed: Double(index) * 30, rate: gRates[(index / 2) % gRates.count]))
        }

        return [("A", a), ("B", b), ("C", c), ("D", d), ("E", e), ("F", f), ("G", g)]
    }

    // MARK: - Summary heart rate

    @Test(arguments: HeartRateRefactorBehaviourPreservationTests.fixtureNames)
    func testSummaryHeartRateIsUnchanged(name: String) throws {
        let points = try #require(fixtures().first { $0.0 == name }).1
            let golden = BehaviourPreservationGoldens.summary[name]!
            var workout = RunWorkout(
                metadata: WorkoutMetadata(name: "golden-\(name)"),
                routePoints: points,
                summary: RunSummary(totalActiveSeconds: 0)
            )
            WorkoutAnalyzer().analyze(&workout)
            let summary = workout.summary

            #expect(
                summary.averageHeartRateBPM == golden.averageHeartRateBPM,
                "\(name): average heart rate moved"
            )
            #expect(
                summary.maxHeartRateBPM == golden.maxHeartRateBPM,
                "\(name): maximum heart rate moved"
            )
            #expect(
                summary.totalActiveSeconds == golden.totalActiveSeconds,
                "\(name): active seconds moved"
            )
            #expect(
                summary.totalDistanceMeters == golden.totalDistanceMeters,
                "\(name): distance moved"
            )
    }

    // MARK: - Timeline distance-range heart rate

    @Test(arguments: HeartRateRefactorBehaviourPreservationTests.fixtureNames)
    func testTimelineDistanceRangeHeartRateIsUnchanged(name: String) throws {
        let points = try #require(fixtures().first { $0.0 == name }).1
            let golden = BehaviourPreservationGoldens.timeline[name]!
            let timeline = WorkoutTimeline(routePoints: points)

            #expect(
                timeline.totalDistanceMeters == golden.totalDistanceMeters,
                "\(name): total distance moved"
            )

            let total = golden.totalDistanceMeters
            for index in 0..<golden.quarters.count {
                let actual = timeline.averageHeartRate(
                    from: total * Double(index) / 4,
                    to: total * Double(index + 1) / 4
                )
                #expect(
                    actual == golden.quarters[index],
                    "\(name): quarter \(index + 1) average heart rate moved"
                )
            }

            #expect(
                timeline.averageHeartRate(from: 0, to: total) == golden.whole,
                "\(name): whole-range average heart rate moved"
            )
            #expect(
                timeline.averageHeartRate(from: total, to: total * 2) == golden.outOfBounds,
                "\(name): out-of-bounds average heart rate moved"
            )
    }

    // MARK: - Legacy snapshot bytes

    /// A snapshot written before standalone heart rate existed must re-encode
    /// byte for byte identically: the new field is optional, absent keys decode
    /// to nil, and nil is omitted on encode. Without this, opening an existing
    /// library and saving it would rewrite every file.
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
