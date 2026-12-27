import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// Personal-record window detection, aggregation, persistence, and backfill.
///
/// All fixtures are synthetic; no real workout data.
@Suite final class PersonalRecordsTests {

    // MARK: - Fixtures

    /// Constant-pace synthetic route. `pauseAtDistance` inserts a recording
    /// gap at that distance: a plateau point in the next route segment whose
    /// elapsed clock jumps by `pauseDuration` while distance holds.
    private func makeRoute(
        totalDistance: Double,
        interval: Double = 100,
        secondsPerMeter: Double = 0.25,
        pauseAtDistance: Double? = nil,
        pauseDuration: Double = 500,
        start: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> [RoutePoint] {
        var points: [RoutePoint] = []
        var segment = 0
        var elapsed = 0.0
        var distance = 0.0
        while distance <= totalDistance {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 1 + distance / 100_000,
                longitude: 1,
                distanceFromStartMeters: distance,
                elapsedSeconds: elapsed,
                routeSegmentIndex: segment
            ))
            if distance == pauseAtDistance, distance < totalDistance {
                elapsed += pauseDuration
                segment += 1
                points.append(RoutePoint(
                    timestamp: start.addingTimeInterval(elapsed),
                    latitude: 1 + distance / 100_000,
                    longitude: 1,
                    distanceFromStartMeters: distance,
                    elapsedSeconds: elapsed,
                    routeSegmentIndex: segment
                ))
            }
            distance += interval
            elapsed += interval * secondsPerMeter
        }
        return points
    }

    private func detectRecords(_ points: [RoutePoint]) -> WorkoutPersonalRecords {
        let context = WorkoutAnalysisContext(
            routePoints: points,
            elevationProfile: ElevationProfile(routePoints: points)
        )
        let detection = try? SegmentDetector.detectSegmentsAndPersonalRecords(
            from: RunWorkout(routePoints: points),
            context: context,
            policy: .runningDefault,
            isCancelled: { false }
        )
        return WorkoutPersonalRecords(windows: detection?.records ?? [])
    }

    // MARK: - Detection

    @Test func testMarathonRouteAttemptsAllWindowsWithExactLengths() {
        let records = detectRecords(makeRoute(totalDistance: 43_000))
        let categories = Set(records.windows.map(\.category))
        #expect(
            categories == [
            .fastest400m, .fastest1km, .fastest1mile, .fastest5km,
            .fastest10km, .fastestHalfMarathon, .fastestMarathon
        ]
        )
        for window in records.windows {
            let nominal = window.category.nominalWindowDistanceMeters
            #expect(
                window.endDistanceMeters - window.startDistanceMeters == nominal,
                "\(window.category.displayName) window must cover its nominal length exactly"
            )
            #expect(
                abs(window.paceSecondsPerKilometer - 250) <= 1e-6,
                "\(window.category.displayName) constant-pace value"
            )
        }
    }

    /// A route exactly as long as a window gives that window the whole run.
    @Test func testMarathonLongRouteYieldsTheWholeRunWindow() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [0.0, 21_097.5, 42_195].map { distance in
            RoutePoint(
                timestamp: start.addingTimeInterval(distance * 0.3),
                latitude: 1 + distance / 100_000,
                longitude: 1,
                distanceFromStartMeters: distance,
                elapsedSeconds: distance * 0.3
            )
        }
        let marathon = try #require(detectRecords(points).windows.first { $0.category == .fastestMarathon })
        #expect(marathon.startDistanceMeters == 0)
        #expect(marathon.endDistanceMeters == 42_195)
        #expect(abs(marathon.paceSecondsPerKilometer - 300) < 1e-9)
    }

    @Test func testRecordWindowSpanningPauseCountsIt() {
        // The only 5 km window spans the 500 s pause at 2 km: 1,250 s of
        // running at 250 s/km make 1,750 s, which is 350 s/km.
        let points = makeRoute(totalDistance: 5_000, pauseAtDistance: 2_000)
        let records = detectRecords(points)
        let window = records.window(for: .fastest5km)
        #expect(window != nil, "5 km record should be attempted")
        guard let window else { return }
        #expect(
            abs(window.paceSecondsPerKilometer - 350) <= 1e-6,
            "pause time counts toward record pace"
        )
        let elapsedSpan = window.endElapsedSeconds - window.startElapsedSeconds
        #expect(
            elapsedSpan == window.elapsedSeconds,
            "the record's time is the time between its ends"
        )
        #expect(
            abs(window.elapsedSeconds - 1_750) <= 1e-6,
            "1,250 s of running and a 500 s pause"
        )
    }

    @Test func restsBetweenRepeatsCountInTheLongerRecords() throws {
        // Five kilometres in 3:40 each, with a 3-minute pause between them.
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for repetition in 0..<5 {
            for step in 0...10 {
                let distance = Double(repetition) * 1_000 + Double(step) * 100
                let elapsed = Double(repetition) * (220 + 180) + Double(step) * 22
                points.append(RoutePoint(
                    timestamp: start.addingTimeInterval(elapsed),
                    latitude: 1 + distance / 100_000,
                    longitude: 1,
                    distanceFromStartMeters: distance,
                    elapsedSeconds: elapsed,
                    routeSegmentIndex: repetition
                ))
            }
        }

        let records = detectRecords(points)
        let fiveKilometres = try #require(records.window(for: .fastest5km))
        #expect(abs(fiveKilometres.elapsedSeconds - (30 * 60 + 20)) <= 1e-6)
        #expect(abs(fiveKilometres.paceSecondsPerKilometer - 364) <= 1e-6)

        // The pauses are at the edges of each repeat, so they stay outside it.
        let kilometre = try #require(records.window(for: .fastest1km))
        #expect(abs(kilometre.elapsedSeconds - (3 * 60 + 40)) <= 1e-6)

        // The rests do not make a kilometre slow.
        let slowest = try #require(
            SegmentDetector.detectSegments(from: RunWorkout(routePoints: points)).first { $0.type == .slowest1km }
        )
        #expect(abs(slowest.durationSeconds - (3 * 60 + 40)) <= 1e-6)
    }

    @Test func testMileAndOneKilometerWindowsOverlapAndPickDifferentStarts() {
        // The 1 km and mile windows must search independently. Three speed
        // sections over 3 km — 260, 240, and 270 s/km — make the fast block
        // exactly 1 km: the 1 km record
        // sits inside it (start 1 km), while the mile is longer than the fast
        // block and starts earlier (390 m, because the leading slow section
        // costs less than the trailing one). The two windows overlap between
        // 1.0 km and 1.999 km.
        let sections: [(end: Double, secondsPerMeter: Double)] = [
            (1_000, 0.26), (2_000, 0.24), (3_000, 0.27)
        ]
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var elapsed = 0.0
        for index in 0...30 {
            let distance = Double(index) * 100
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 1 + distance / 100_000,
                longitude: 1,
                distanceFromStartMeters: distance,
                elapsedSeconds: elapsed,
                routeSegmentIndex: 0
            ))
            if index < 30 {
                let speed = sections.first { distance < $0.end }!.secondsPerMeter
                elapsed += 100 * speed
            }
        }

        let records = detectRecords(points)
        let oneKm = records.window(for: .fastest1km)
        let mile = records.window(for: .fastest1mile)
        #expect(oneKm != nil)
        #expect(mile != nil)
        guard let oneKm, let mile else { return }

        // The 1 km record is the fast block itself: exactly 240 s/km.
        #expect(abs(oneKm.startDistanceMeters - 1_000) <= 1e-9)
        #expect(abs(oneKm.paceSecondsPerKilometer - 240) <= 1e-9)

        // The mile starts at 390 m: 610 m at 260 and 999.344 m of the fast
        // kilometre at 240 = 398.44256 s over 1'609.344 m.
        #expect(abs(mile.startDistanceMeters - 390) <= 1e-9)
        #expect(
            abs(mile.endDistanceMeters - (390 + PersonalRecordCategory.fastest1mile.nominalWindowDistanceMeters!)) <= 1e-9
        )
        let expectedMilePace = 398.44256
            / PersonalRecordCategory.fastest1mile.nominalWindowDistanceMeters!
            * 1_000
        #expect(abs(mile.paceSecondsPerKilometer - expectedMilePace) <= 1e-6)

        // The windows overlap yet pick different starts.
        #expect(oneKm.startDistanceMeters != mile.startDistanceMeters)
        #expect(mile.startDistanceMeters < oneKm.startDistanceMeters)
        #expect(oneKm.startDistanceMeters < mile.endDistanceMeters)
        #expect(oneKm.endDistanceMeters - 1e-9 < 3_000)
    }

    @Test func testSinglePointRouteProducesEmptyComputedRecords() {
        // Computed-with-nothing, not nil: the marker semantics distinguish
        // "attempted none" from "never computed".
        let records = detectRecords([
            RoutePoint(timestamp: Date(), latitude: 1, longitude: 1,
                       distanceFromStartMeters: 0, elapsedSeconds: 0)
        ])
        #expect(records.windows.isEmpty)
    }

    // MARK: - Analyzer stamping

    @Test func testAnalyzerStampsRecordsAndKeepsFiveSegmentKinds() {
        var workout = RunWorkout(routePoints: makeRoute(totalDistance: 5_000))
        WorkoutAnalyzer().analyze(&workout)
        #expect(
            workout.personalRecords != nil,
            "analysis pass must stamp the records marker"
        )
        let categories = Set(workout.personalRecords?.windows.map(\.category) ?? [])
        #expect(categories == [.fastest400m, .fastest1km, .fastest1mile, .fastest5km])
        // The public segment list has only the five segment-highlight kinds.
        let segmentTypes = Set(workout.segments.map(\.type))
        #expect(
            segmentTypes.isSubset(of: [
            .fastest400m, .fastest1km, .slowest1km, .biggestClimb, .biggestDescent
        ])
        )
    }

    // MARK: - Codable tolerance

    @Test func testSnapshotWithoutRecordsDecodesAsNil() throws {
        var workout = RunWorkout(routePoints: makeRoute(totalDistance: 5_000))
        WorkoutAnalyzer().analyze(&workout)
        let data = try JSONEncoder().encode(workout)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.removeValue(forKey: "personalRecords") != nil)
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(RunWorkout.self, from: legacyData)
        #expect(
            decoded.personalRecords == nil,
            "legacy snapshots decode without records instead of failing"
        )
    }

    @Test func testRecordsRoundTripThroughCodable() throws {
        let records = detectRecords(makeRoute(totalDistance: 5_000))
        var workout = RunWorkout(routePoints: makeRoute(totalDistance: 5_000))
        workout.personalRecords = records
        let decoded = try JSONDecoder().decode(
            RunWorkout.self,
            from: JSONEncoder().encode(workout)
        )
        #expect(decoded.personalRecords == records)
    }

    // MARK: - Aggregation

    private func makeAggregationWorkout(
        id: UUID = UUID(),
        name: String,
        daysAgo: Int,
        distance: Double = 5_000,
        pace5k: Double? = nil,
        ascentCorrected: Double = 0,
        ascentRaw: Double? = nil,
        hasRecords: Bool = true
    ) -> RunWorkout {
        let date = Date(timeIntervalSince1970: 1_700_000_000 - Double(daysAgo) * 86_400)
        var windows: [PersonalRecordWindow] = []
        if let pace5k {
            windows.append(PersonalRecordWindow(
                category: .fastest5km,
                startDistanceMeters: 0,
                endDistanceMeters: 5_000,
                startElapsedSeconds: 0,
                endElapsedSeconds: pace5k * 5,
                elapsedSeconds: pace5k * 5,
                paceSecondsPerKilometer: pace5k,
                averageHeartRateBPM: 160,
                sourcePointRange: 0..<10
            ))
        }
        var workout = RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, startDate: date),
            source: .gpx,
            routePoints: makeRoute(totalDistance: distance, start: date),
            summary: RunSummary(
                totalDistanceMeters: distance,
                totalElapsedSeconds: 1_800,
                totalActiveSeconds: 1_800,
                elevationGainMeters: ascentCorrected,
                rawElevationGainMeters: ascentRaw
            )
        )
        workout.personalRecords =
            hasRecords ? WorkoutPersonalRecords(windows: windows) : nil
        return workout
    }

    @Test func testAggregationPicksBestAndBuildsProgression() {
        // Oldest → newest: 300, 280 (new best), 290 (no improvement).
        let workouts = [
            makeAggregationWorkout(name: "A", daysAgo: 30, pace5k: 300),
            makeAggregationWorkout(name: "B", daysAgo: 20, pace5k: 280),
            makeAggregationWorkout(name: "C", daysAgo: 10, pace5k: 290)
        ]
        let snapshot = PersonalRecordsAggregator.aggregate(workouts: workouts.summaries)
        let row = snapshot.row(for: .fastest5km)
        #expect(row?.best?.workoutName == "B")
        #expect(
            row?.history.map(\.workoutName) == ["A", "B"],
            "only set-or-beat efforts appear in the progression"
        )
        // Best is always the latest progression event.
        #expect(row?.best?.value == row?.history.last?.value)
        // Attempted-vs-not rows exist for every category.
        #expect(snapshot.rows.count == PersonalRecordCategory.allCases.count)
    }

    @Test func testEqualEffortDoesNotReplaceStandingHolder() {
        let workouts = [
            makeAggregationWorkout(name: "First", daysAgo: 20, pace5k: 280),
            makeAggregationWorkout(name: "Equal", daysAgo: 10, pace5k: 280)
        ]
        let row = PersonalRecordsAggregator.aggregate(workouts: workouts.summaries).row(for: .fastest5km)
        #expect(
            row?.best?.workoutName == "First",
            "an exactly equal effort never replaces the earlier holder"
        )
        #expect(row?.history.count == 1)
    }

    @Test func testLongestRunAndBiggestAscentUseSummariesWithRawFallback() {
        let workouts = [
            makeAggregationWorkout(
                name: "Short Hilly", daysAgo: 20, distance: 8_000,
                ascentCorrected: 0, ascentRaw: 300
            ),
            makeAggregationWorkout(
                name: "Long Flat", daysAgo: 10, distance: 15_000,
                ascentCorrected: 500, ascentRaw: nil
            )
        ]
        let snapshot = PersonalRecordsAggregator.aggregate(workouts: workouts.summaries)
        #expect(snapshot.row(for: .longestRun)?.best?.workoutName == "Long Flat")
        #expect(snapshot.row(for: .longestRun)?.best?.value == 15_000)
        #expect(snapshot.row(for: .biggestAscent)?.best?.workoutName == "Long Flat")
        #expect(snapshot.row(for: .biggestAscent)?.best?.value == 500)
        // The corrected-empty workout still contributes its raw ascent.
        #expect(snapshot.row(for: .biggestAscent)?.history.count == 2)
        // Whole-run categories carry no window.
        #expect(snapshot.row(for: .longestRun)?.best?.window == nil)
    }

    @Test func testNeverAttemptedCategoryHasNoBestAndEmptyHistory() {
        let snapshot = PersonalRecordsAggregator.aggregate(
            workouts: [makeAggregationWorkout(name: "A", daysAgo: 1, pace5k: 300)].summaries
        )
        let marathon = snapshot.row(for: .fastestMarathon)
        #expect(marathon?.best == nil)
        #expect(marathon?.history.isEmpty ?? false)
    }

    @Test func testHistoryIsCappedToLastTenImprovements() {
        // 11 improvements: one above the limit of 10.
        let workouts = (0..<11).map { index in
            makeAggregationWorkout(
                name: "Run \(index)",
                daysAgo: 40 - index,
                pace5k: 400 - Double(index) * 5
            )
        }
        let row = PersonalRecordsAggregator.aggregate(workouts: workouts.summaries).row(for: .fastest5km)
        #expect(row?.history.count == 10)
        #expect(
            row?.best?.workoutName == "Run 10",
            "capping history never drops the current holder"
        )
    }

    @Test func testPendingBackfillCountTracksUncomputedSnapshots() {
        let workouts = [
            makeAggregationWorkout(name: "A", daysAgo: 1, pace5k: 300),
            makeAggregationWorkout(name: "B", daysAgo: 2, pace5k: nil, hasRecords: false),
            makeAggregationWorkout(name: "C", daysAgo: 3, pace5k: 320, hasRecords: false)
        ]
        let snapshot = PersonalRecordsAggregator.aggregate(workouts: workouts.summaries)
        #expect(snapshot.includedWorkoutCount == 3)
        #expect(snapshot.pendingBackfillWorkoutCount == 2)
        #expect(snapshot.currentHolders[.fastest5km]?.workoutName == "A")
    }

    // MARK: - Accessibility

    @Test func testAccessibilitySummaryAnnouncesStandingRecords() {
        let snapshot = PersonalRecordsAggregator.aggregate(
            workouts: [makeAggregationWorkout(name: "A", daysAgo: 1, pace5k: 300)].summaries
        )
        let summary = PersonalRecordsAccessibilitySummary(
            scopeDescription: "entire library",
            snapshot: snapshot
        )
        let spoken = summary.spokenSummary
        #expect(spoken.contains("Personal records."))
        #expect(spoken.contains("Fastest 5 km 25:00, set on"))
        #expect(spoken.contains("Fastest Marathon not attempted."))
        #expect(spoken.contains("1 run in scope."))
        let clock = "Record times count paused time, like a race clock."
        #expect(spoken.contains(clock))

        // Without a pace record, there is no clock to name.
        let withoutPace = PersonalRecordsAccessibilitySummary(
            scopeDescription: "entire library",
            snapshot: PersonalRecordsAggregator.aggregate(
                workouts: [makeAggregationWorkout(name: "A", daysAgo: 1)].summaries
            )
        ).spokenSummary
        #expect(withoutPace.contains("Longest run"))
        #expect(!withoutPace.contains(clock))
    }

    /// A record is read as the time of its window: "25:00" for 5 km, where a
    /// bare pace would claim five minutes.
    @Test func testRecordTextIsTheTimeOfTheWindow() throws {
        let snapshot = PersonalRecordsAggregator.aggregate(
            workouts: [makeAggregationWorkout(name: "A", daysAgo: 1, pace5k: 300)].summaries
        )
        let locale = Locale(identifier: "en_US")
        let fastest = try #require(snapshot.row(for: .fastest5km)?.best)
        #expect(fastest.valueText(for: .fastest5km, locale: locale) == "25:00")
        let longest = try #require(snapshot.row(for: .longestRun)?.best)
        #expect(
            longest.valueText(for: .longestRun, locale: locale)
                == DisplayFormatter.formatDistanceKm(longest.value, locale: locale)
        )
    }

    // MARK: - Backfill

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersonalRecordsTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeStoredLibrary(workoutCount: Int) async throws -> WorkoutLibraryStoreActor {
        let store = WorkoutLibraryStoreActor(
            store: SwiftDataWorkoutLibraryStore(rootURL: tempDir)
        )
        for index in 0..<workoutCount {
            var workout = RunWorkout(
                metadata: WorkoutMetadata(
                    name: "Backfill \(index)",
                    startDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
                ),
                source: .gpx,
                routePoints: makeRoute(totalDistance: 5_000 + Double(index) * 100)
            )
            // No analysis pass ran here, so the backfill has work.
            workout.personalRecords = nil
            try await store.addWorkout(workout, select: index == 0)
        }
        return store
    }

    @Test func testBackfillComputesRecordsAndIsIdempotent() async throws {
        let store = try await makeStoredLibrary(workoutCount: 3)

        final class UpdateCollector: Sendable {
            private let items = Mutex<[WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate]>([])
            func append(
                _ update: WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate
            ) {
                items.withLock { $0.append(update) }
            }
            var all: [WorkoutLibraryStoreActor.PersonalRecordsBackfillUpdate] {
                items.withLock { $0 }
            }
        }
        let collector = UpdateCollector()
        let first = await store.backfillPersonalRecords { update in
            collector.append(update)
        }
        #expect(first.computedCount == 3)
        #expect(first.skippedCount == 0)
        let updates = collector.all
        #expect(updates.count == 3)
        #expect(updates.allSatisfy { $0.computedWorkout != nil })

        // Each update carries the run's records.
        for update in updates {
            let workout = try #require(update.computedWorkout)
            #expect(
                !(workout.personalRecords?.windows.isEmpty ?? true),
                "5 km synthetic routes must gain at least the 400 m and 1 km windows"
            )
        }

        // Second pass is a pure skip: the nil marker is the idempotence key.
        let second = await store.backfillPersonalRecords()
        #expect(second.computedCount == 0)
        #expect(second.skippedCount == 3)
    }

    @Test func testCancelledBackfillIsResumable() async throws {
        let store = try await makeStoredLibrary(workoutCount: 3)

        final class CancelBox: Sendable {
            private let box = Mutex<(@Sendable () -> Void)?>(nil)
            var cancel: (@Sendable () -> Void)? {
                get { box.withLock { $0 } }
                set { box.withLock { $0 = newValue } }
            }
        }
        let box = CancelBox()
        let task = Task {
            await store.backfillPersonalRecords(policy: .runningDefault) { update in
                if update.completedCount >= 1 {
                    box.cancel?()
                }
            }
        }
        box.cancel = { task.cancel() }

        let partial = await task.value
        #expect(
            partial.computedCount < 3,
            "cancellation must stop the pass before completion"
        )
        #expect(
            partial.computedCount > 0,
            "work completed before cancelling stays applied"
        )
        #expect(
            partial.failedCount == 0,
            Comment(
                rawValue: "cancelling is not a failure: a run interrupted mid-detection "
                    + "keeps its unset marker for the next pass"
            )
        )
        #expect(partial.saveFailureCount == 0)

        // A later pass finishes the remainder.
        let resume = await store.backfillPersonalRecords()
        #expect(resume.computedCount == 3 - partial.computedCount)
        #expect(resume.skippedCount == partial.computedCount)
    }
}
