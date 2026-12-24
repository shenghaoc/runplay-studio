import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// The heart-rate single-accessor invariant.
///
/// Heart rate lives **either** on the GPS route points **or** in the standalone
/// series, never in both. `forEachHeartRateSample`, `heartRateSamples` and
/// `heartRateBPM(atRoutePointIndex:)` read whichever holds it. Recorded laps,
/// route colouring and the comparison's metric points read the route points
/// alone. Construction enforces the exclusivity;
/// these tests pin it on routed workouts, route-less workouts and decoded
/// snapshots so a future producer cannot accidentally double-store and silently
/// double-count.
///
/// The Apple Health export is what makes the standalone series necessary: its
/// route GPX files carry position, elevation, speed, course and accuracy but no
/// heart rate, so even a *routed* Health run keeps heart rate in the series.
/// That is exactly why the source cannot be inferred from `hasRoute`.
@Suite struct HeartRateSingleAccessorTests {

    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    private func point(
        elapsed: Double,
        rate: Double?,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: origin.addingTimeInterval(elapsed),
            latitude: 47.3769 + elapsed * 0.00001,
            longitude: 8.5417 + elapsed * 0.00001,
            distanceFromStartMeters: 3 * elapsed,
            elapsedSeconds: elapsed,
            heartRateBPM: rate,
            routeSegmentIndex: segment
        )
    }

    private func sample(elapsed: Double, rate: Double?) -> HeartRateSample {
        HeartRateSample(elapsedSeconds: elapsed, heartRateBPM: rate, segmentIndex: 0)
    }

    // MARK: - Source resolution

    /// Routed workout with heart rate on the points: source is `.routePoints`
    /// and no standalone series is stored.
    @Test func testRoutedWorkoutReadsHeartRateFromRoutePoints() {
        let points = (0...10).map { point(elapsed: Double($0) * 30, rate: 140) }
        let workout = RunWorkout(routePoints: points)

        #expect(workout.heartRateSampleSource == .routePoints)
        #expect(workout.heartRateSeries == nil)
        #expect(workout.heartRateSamples.count == points.count)
        #expect(workout.heartRateSamples.first?.heartRateBPM == 140)
        // The accessor reproduces each point's own reading verbatim.
        for index in points.indices {
            #expect(
                workout.heartRateBPM(atRoutePointIndex: index) == points[index].heartRateBPM
            )
        }
    }

    /// Route-less workout with a standalone series: source is
    /// `.standaloneSeries`.
    @Test func testRouteLessWorkoutReadsHeartRateFromStandaloneSeries() {
        let series = (0...10).map { sample(elapsed: Double($0) * 30, rate: 150) }
        let workout = RunWorkout(
            heartRateSeries: series
        )

        #expect(!workout.hasRoute)
        #expect(workout.heartRateSampleSource == .standaloneSeries)
        #expect(workout.heartRateSeries?.count == series.count)
        #expect(workout.heartRateSamples.count == series.count)
        #expect(workout.heartRateSamples.first?.heartRateBPM == 150)
    }

    /// The Health-export shape: a **routed** workout whose heart rate still lives
    /// in the series, because its route points carry none. This is the case that
    /// breaks any consumer branching on `routePoints.isEmpty` to find heart rate.
    @Test func testRoutedWorkoutWithStandaloneHeartRateUsesSeries() {
        // Route points with coordinates but no heart rate at all.
        let points = (0...10).map { point(elapsed: Double($0) * 30, rate: nil) }
        let series = (0...10).map { sample(elapsed: Double($0) * 30, rate: 155) }
        let workout = RunWorkout(
            routePoints: points,
            heartRateSeries: series
        )

        #expect(workout.hasRoute)
        #expect(workout.heartRateSampleSource == .standaloneSeries)
        #expect(workout.heartRateSeries?.count == series.count)
        // Indexed lookup resolves through the series by elapsed time, not
        // through the (empty) point readings.
        for index in points.indices {
            #expect(workout.heartRateBPM(atRoutePointIndex: index) == 155)
        }
    }

    /// No heart rate anywhere: source is `.none`, the series is not stored, and
    /// `hasHeartRateData` is false. The accessor still visits one sample per
    /// route point — with a nil reading — because gap positions are meaningful
    /// evidence for interval weighting, not noise to compact away.
    @Test func testWorkoutWithoutHeartRateResolvesToNone() {
        let points = (0...10).map { point(elapsed: Double($0) * 30, rate: nil) }
        let workout = RunWorkout(routePoints: points)

        #expect(workout.heartRateSampleSource == .none)
        #expect(workout.heartRateSeries == nil)
        #expect(workout.heartRateSamples.count == points.count)
        #expect(workout.heartRateSamples.allSatisfy { $0.heartRateBPM == nil })
        #expect(!workout.hasHeartRateData)
    }

    /// A route-less run whose only heart rate is a standalone series still
    /// counts as having heart-rate data; the run detail's notice reads this.
    @Test func testRouteLessWorkoutWithASeriesHasHeartRateData() {
        let workout = RunWorkout(
            heartRateSeries: [sample(elapsed: 0, rate: 120), sample(elapsed: 60, rate: 130)]
        )

        #expect(workout.hasHeartRateData)
    }

    // MARK: - Exclusivity enforcement at construction

    /// The single-source invariant: supplying a series to a workout whose route
    /// points already carry valid heart rate drops the series. Never both.
    @Test func testSeriesIsDroppedWhenRoutePointsCarryHeartRate() {
        let points = (0...10).map { point(elapsed: Double($0) * 30, rate: 140) }
        let series = (0...10).map { sample(elapsed: Double($0) * 30, rate: 999) }
        let workout = RunWorkout(
            routePoints: points,
            heartRateSeries: series
        )

        #expect(workout.heartRateSeries == nil)
        #expect(workout.heartRateSampleSource == .routePoints)
        // The dropped series' bogus reading must never surface.
        #expect(workout.heartRateSamples.first?.heartRateBPM == 140)
        #expect(workout.heartRateSamples.first?.heartRateBPM != 999)
    }

    /// A series carrying no valid reading anywhere is inert: it is not stored,
    /// so the workout reports `.none` rather than a series of nils.
    @Test func testSeriesWithoutAnyValidReadingIsNotStored() {
        let series = (0...10).map { sample(elapsed: Double($0) * 30, rate: nil) }
        let workout = RunWorkout(heartRateSeries: series)

        #expect(workout.heartRateSeries == nil)
        #expect(workout.heartRateSampleSource == .none)
    }

    /// An out-of-order series is sorted into the elapsed-time domain and clamped
    /// monotonic, so no consumer can produce a negative interval weight from it.
    /// The clamp starts at zero, so the sample before the start moves to zero.
    @Test func testSeriesIsSortedAndMonotonicallyClamped() {
        let shuffled = [
            sample(elapsed: 60, rate: 150),
            sample(elapsed: 0, rate: 140),
            sample(elapsed: 30, rate: 145),
            sample(elapsed: -15, rate: 135),
        ]
        let workout = RunWorkout(heartRateSeries: shuffled)

        #expect(workout.heartRateSamples.map(\.elapsedSeconds) == [0, 0, 30, 60])
        #expect(workout.heartRateSamples.map(\.heartRateBPM) == [135, 140, 145, 150])
    }

    // MARK: - Exclusivity enforcement on later writes

    /// Assigning the series after construction runs the same sanitizer, so a
    /// caller cannot store an unsorted, non-finite or inert series that way.
    @Test func testAssigningTheSeriesAfterConstructionIsSanitized() throws {
        var workout = RunWorkout()
        workout.heartRateSeries = [
            sample(elapsed: 120, rate: 150),
            sample(elapsed: .nan, rate: 155),
            sample(elapsed: 0, rate: 140),
            sample(elapsed: .infinity, rate: 160),
            sample(elapsed: 60, rate: 145),
        ]
        #expect(try #require(workout.heartRateSeries).map(\.elapsedSeconds) == [0, 60, 120])

        // A write in place goes through the same path.
        workout.heartRateSeries?.append(sample(elapsed: 30, rate: 142))
        #expect(try #require(workout.heartRateSeries).map(\.elapsedSeconds) == [0, 30, 60, 120])

        // A series with no valid reading is not stored.
        workout.heartRateSeries = [sample(elapsed: 0, rate: nil)]
        #expect(workout.heartRateSeries == nil)
    }

    /// Assigning a series to a workout whose route points carry heart rate
    /// leaves the route as the only source, exactly as construction does.
    @Test func testAssigningASeriesToARouteThatCarriesHeartRateDropsIt() {
        let points = (0...10).map { point(elapsed: Double($0) * 30, rate: 140) }
        var workout = RunWorkout(routePoints: points)
        workout.heartRateSeries = (0...10).map { sample(elapsed: Double($0) * 30, rate: 999) }

        #expect(workout.heartRateSeries == nil)
        #expect(workout.heartRateSampleSource == .routePoints)
        #expect(workout.heartRateSamples.first?.heartRateBPM == 140)
    }

    // MARK: - Consumers read through the accessor, not routePoints

    /// The summary heart-rate aggregate uses the accessor, so a route-less run's
    /// standalone series produces summary average/max just like a routed run.
    @Test func testSummaryHeartRateReadsThroughAccessorForRouteLessRun() {
        let series = (0...10).map { sample(elapsed: Double($0) * 30, rate: 140 + Double($0)) }
        var workout = RunWorkout(
            summary: RunSummary(totalDistanceMeters: 3_000, totalElapsedSeconds: 300),
            heartRateSeries: series
        )
        WorkoutAnalyzer().analyze(&workout)

        #expect(workout.summary.averageHeartRateBPM != nil)
        #expect(workout.summary.maxHeartRateBPM == 150)
        // Mean of 140...150.
        #expect(abs((workout.summary.averageHeartRateBPM ?? 0) - 145) <= 0.5)
    }

    // MARK: - Route-carried heart rate

    /// A snapshot whose heart rate rides on its route points omits the
    /// standalone series key and decodes with a nil series.
    @Test func testRouteHeartRateSnapshotDecodesWithoutHeartRateSeries() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = RunWorkout(
            source: .fit,
            routePoints: [
                RoutePoint(
                    timestamp: start, latitude: 47.3769, longitude: 8.5417,
                    distanceFromStartMeters: 0, elapsedSeconds: 0, heartRateBPM: 141
                ),
                RoutePoint(
                    timestamp: start.addingTimeInterval(30), latitude: 47.377,
                    longitude: 8.5418, distanceFromStartMeters: 90,
                    elapsedSeconds: 30, heartRateBPM: 143
                )
            ],
            summary: RunSummary(totalDistanceMeters: 90, totalElapsedSeconds: 30)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(workout)
        #expect(!String(decoding: data, as: UTF8.self).contains("heartRateSeries"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RunWorkout.self, from: data)
        #expect(decoded.heartRateSeries == nil)
        #expect(decoded.heartRateSampleSource == .routePoints)
        #expect(decoded.heartRateSamples.count == 2)
        #expect(decoded.heartRateBPM(atRoutePointIndex: 1) == 143)
    }

    /// A snapshot that *does* carry a standalone series round-trips it exactly,
    /// including the source resolution.
    @Test func testStandaloneSeriesRoundTripsThroughCoding() throws {
        let series = (0...4).map { sample(elapsed: Double($0) * 60, rate: 148 + Double($0)) }
        let workout = RunWorkout(
            summary: RunSummary(totalDistanceMeters: 1_500, totalElapsedSeconds: 240),
            heartRateSeries: series
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(workout)
        let decoded = try JSONDecoder().decode(RunWorkout.self, from: data)

        #expect(decoded.heartRateSeries == workout.heartRateSeries)
        #expect(decoded.heartRateSampleSource == .standaloneSeries)
        #expect(decoded.heartRateSamples.count == series.count)
    }

    // MARK: - Derived analysis reads the standalone series

    /// A routed run whose heart rate lives only in the standalone series, the
    /// shape an Apple Health export run takes: 3.6 km of route points with no
    /// reading on any of them, and a reading every 30 seconds in the series.
    private func routedRunWithStandaloneSeries() -> RunWorkout {
        RunWorkout(
            routePoints: (0...40).map { point(elapsed: Double($0) * 30, rate: nil) },
            heartRateSeries: (0...40).map { sample(elapsed: Double($0) * 30, rate: $0 < 20 ? 120 : 160) }
        )
    }

    @Test func testAnalysisKeepsTheStandaloneSeriesForSplitAndRecordAverages() throws {
        var workout = routedRunWithStandaloneSeries()
        WorkoutAnalyzer().analyze(&workout)

        #expect(workout.heartRateSampleSource == .standaloneSeries)
        #expect(workout.splits.count >= 3)
        for split in workout.splits {
            #expect(split.averageHeartRateBPM != nil, "split \(split.splitIndex) lost the series' heart rate")
        }
        // The first kilometre lies entirely in the 120 bpm half.
        #expect(try abs(#require(workout.splits.first?.averageHeartRateBPM) - 120) <= 0.5)
        let windows = try #require(workout.personalRecords?.windows)
        #expect(!windows.isEmpty)
        for window in windows {
            #expect(window.averageHeartRateBPM != nil, "\(window.category) lost the series' heart rate")
        }
    }

    @Test func testPersonalRecordBackfillKeepsTheStandaloneSeries() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hr-backfill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: root))
        var workout = routedRunWithStandaloneSeries()
        WorkoutAnalyzer().analyze(&workout)
        // The backfill computes records only for a workout without them.
        workout.personalRecords = nil
        try await store.addWorkout(workout, select: true)

        final class Latest: Sendable {
            private let stored = Mutex<RunWorkout?>(nil)
            func set(_ workout: RunWorkout) { stored.withLock { $0 = workout } }
            var workout: RunWorkout? { stored.withLock { $0 } }
        }
        let latest = Latest()
        let result = await store.backfillPersonalRecords { update in
            if let computed = update.computedWorkout { latest.set(computed) }
        }

        #expect(result.computedCount == 1)
        let windows = try #require(latest.workout?.personalRecords?.windows)
        #expect(!windows.isEmpty)
        for window in windows {
            #expect(window.averageHeartRateBPM != nil, "\(window.category) lost the series' heart rate")
        }
    }
}
