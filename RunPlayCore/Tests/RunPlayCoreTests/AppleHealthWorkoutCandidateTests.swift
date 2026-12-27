import GameplayKit
import Foundation
import Testing
@testable import RunPlayCore

/// Candidate construction and duplicate flagging.
///
/// Scans are built directly rather than parsed, so each case states the exact
/// windows and heart rate it is about. One end-to-end test parses a small
/// document to show the scan's in-window join reaching a candidate unchanged.
/// Every value here is invented.
@Suite struct AppleHealthWorkoutCandidateTests {

    // MARK: - Builders

    private func window(
        _ start: Int64,
        _ end: Int64,
        activityType: String = "HKWorkoutActivityTypeRunning"
    ) -> AppleHealthWorkoutWindow {
        AppleHealthWorkoutWindow(
            startSeconds: start,
            endSeconds: end,
            activityType: activityType,
            utcOffsetSeconds: 0
        )
    }

    private func entry(
        _ start: Int64,
        _ end: Int64,
        route: String? = nil,
        activityType: String = "HKWorkoutActivityTypeRunning",
        statistics: [AppleHealthWorkoutStatistic] = []
    ) -> AppleHealthExportScan.WorkoutEntry {
        AppleHealthExportScan.WorkoutEntry(
            window: window(start, end, activityType: activityType),
            statistics: statistics,
            routeArchivePath: route
        )
    }

    private func scan(_ entries: [AppleHealthExportScan.WorkoutEntry]) -> AppleHealthExportScan {
        AppleHealthExportScan(workouts: entries)
    }

    private func distanceStatistic(
        _ sum: Double,
        unit: String = "km"
    ) -> AppleHealthWorkoutStatistic {
        AppleHealthWorkoutStatistic(
            type: "HKQuantityTypeIdentifierDistanceWalkingRunning",
            unit: unit,
            sum: sum
        )
    }

    /// Statuses as the archive scan gives them, in the export's order.
    private func statuses(
        _ entries: [AppleHealthExportScan.WorkoutEntry],
        library: [AppleHealthLibraryRunWindow] = []
    ) -> [AppleHealthCandidateStatus] {
        var candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan(entries))
        AppleHealthWorkoutCandidateBuilder.flagDuplicates(in: &candidates, existingLibraryRuns: library)
        return candidates.map(\.status)
    }

    // MARK: - Running-only policy

    @Test func testMixedActivitiesKeepOnlyRunsAndPreserveDocumentOrdinals() {
        let input = scan([
            entry(0, 100, activityType: "HKWorkoutActivityTypeCycling"),
            entry(200, 300),
            entry(400, 500, activityType: "HKWorkoutActivityTypeWalking"),
            entry(600, 700),
            entry(800, 900, activityType: "HKWorkoutActivityTypeMadeUp"),
        ])
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: input)
        #expect(candidates.map(\.sourceIndex) == [1, 3])
        #expect(candidates.allSatisfy { $0.window.activityType == "HKWorkoutActivityTypeRunning" })
    }

    @Test func testOverlappingNonRunningWorkoutsCannotFlagARun() {
        #expect(statuses([
            entry(1_000, 2_000, activityType: "HKWorkoutActivityTypeCycling"),
            entry(1_000, 2_000),
            entry(1_500, 2_500, activityType: "HKWorkoutActivityTypeWalking"),
        ]) == [.ready])
    }

    // MARK: - Route presence and provenance

    @Test func testRouteLessCandidateReportsSourceReportedDistance() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000),
        ]))

        #expect(candidates.count == 1)
        let candidate = candidates[0]
        #expect(!candidate.hasRoute)
        #expect(candidate.distanceProvenance == .sourceReported)
        #expect(candidate.status == .ready)
    }

    @Test func testRoutedCandidateReportsGPSDerivedDistance() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, route: "apple_health_export/workout-routes/route_1.gpx"),
        ]))

        #expect(candidates.count == 1)
        #expect(candidates[0].hasRoute)
        #expect(candidates[0].distanceProvenance == .gpsDerived)
    }

    /// A route file the archive cannot supply leaves the run route-less. The
    /// candidate keeps the path, so the review can say what was named, but it
    /// neither has a route nor promises a distance measured from one.
    @Test func testACandidateWhoseRouteFileIsMissingReportsNoRoute() {
        var candidate = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, route: "apple_health_export/workout-routes/route_1.gpx"),
        ]))[0]
        // Only the archive scan can tell; a candidate built from the document
        // alone takes the named file to be there.
        #expect(!candidate.isRouteFileMissing)
        #expect(!candidate.namesMissingRouteFile)

        candidate.isRouteFileMissing = true

        #expect(candidate.routeArchivePath == "apple_health_export/workout-routes/route_1.gpx")
        #expect(candidate.namesMissingRouteFile)
        #expect(!candidate.hasRoute)
        #expect(candidate.distanceProvenance == .sourceReported)
    }

    @Test func testSourceDistanceIsConvertedToMeters() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, statistics: [distanceStatistic(5.2)]),
        ]))

        #expect(candidates[0].sourceDistanceMeters == 5_200)
    }

    @Test func testOnlyAWalkingRunningDistanceIsARunsDistance() {
        let cycling = AppleHealthWorkoutStatistic(
            type: "HKQuantityTypeIdentifierDistanceCycling",
            unit: "km",
            sum: 10
        )
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, statistics: [cycling, distanceStatistic(5)]),
            entry(3_000, 4_000, statistics: [cycling]),
        ]))

        #expect(candidates.map(\.sourceDistanceMeters) == [5_000, nil])
    }

    @Test func testANegativeOrOverflowingDistanceIsNoDistance() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, statistics: [distanceStatistic(-5)]),
            entry(3_000, 4_000, statistics: [distanceStatistic(1e306)]),
            entry(5_000, 6_000, statistics: [distanceStatistic(-1), distanceStatistic(5)]),
        ]))

        #expect(candidates.map(\.sourceDistanceMeters) == [nil, nil, 5_000])
    }

    @Test func testUnrecognizedDistanceUnitYieldsNoDistance() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, statistics: [distanceStatistic(5.2, unit: "furlong")]),
        ]))

        #expect(candidates[0].sourceDistanceMeters == nil)
    }

    // MARK: - Heart rate

    /// End to end: a reading inside the window survives to the candidate and one
    /// outside it never arrives.
    @Test func testOnlyInWindowHeartRateReachesACandidate() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <HealthData locale="en_US">
        <Record type="HKQuantityTypeIdentifierHeartRate" value="150" \
        startDate="2026-09-01 08:30:00 +0000" endDate="2026-09-01 08:30:00 +0000"/>
        <Record type="HKQuantityTypeIdentifierHeartRate" value="99" \
        startDate="2026-09-01 06:00:00 +0000" endDate="2026-09-01 06:00:00 +0000"/>
        <Workout workoutActivityType="HKWorkoutActivityTypeRunning" \
        startDate="2026-09-01 08:00:00 +0000" endDate="2026-09-01 09:00:00 +0000"/>
        </HealthData>
        """
        let scan = try AppleHealthExportParser().parse(
            openStream: { InputStream(data: Data(xml.utf8)) }
        )
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan)

        #expect(candidates.count == 1)
        #expect(candidates[0].heartRate.map(\.beatsPerMinute) == [150])
    }

    // MARK: - Overlap within the export

    @Test func testOneOfTwoIdenticalRunsIsKept() {
        #expect(statuses([entry(1_000, 2_000), entry(1_000, 2_000)]) == [.ready, .possibleDuplicate])
        // A window without a length overlaps nothing, but it can match.
        #expect(statuses([entry(1_000, 1_000), entry(1_000, 1_000)]) == [.ready, .possibleDuplicate])
    }

    @Test func testTheLongerOfTwoOverlappingRunsIsKept() {
        #expect(statuses([entry(1_000, 2_000), entry(1_500, 2_600)]) == [.possibleDuplicate, .ready])
        #expect(statuses([entry(1_000, 2_000), entry(1_500, 2_500)]) == [.ready, .possibleDuplicate])
    }

    /// A and C do not overlap, so leaving out B is enough to keep both.
    @Test func testAChainKeepsEveryRunThatOverlapsNoKeptRun() {
        let (a, c) = (entry(1_000, 2_000), entry(2_500, 3_500))
        #expect(statuses([a, entry(1_900, 2_600), c]) == [.ready, .possibleDuplicate, .ready])
        // A longer B is kept first, and it overlaps both.
        #expect(statuses([a, entry(1_500, 3_000), c]) == [.possibleDuplicate, .ready, .possibleDuplicate])
    }

    @Test func testARouteOutranksHeartRateAndHeartRateOutranksLength() {
        let route = "apple_health_export/workout-routes/route_1.gpx"
        let long = entry(1_000, 3_000)
        var withHeartRate = entry(1_000, 2_000)
        withHeartRate.heartRate = [
            AppleHealthHeartRateReading(startSeconds: 1_100, durationSeconds: 0, beatsPerMinute: 150)
        ]
        let routed = entry(1_000, 1_500, route: route)

        #expect(statuses([long, withHeartRate]) == [.possibleDuplicate, .ready])
        #expect(statuses([long, withHeartRate, routed]) == [.possibleDuplicate, .possibleDuplicate, .ready])
        #expect(statuses([entry(1_000, 2_000), entry(1_000, 2_000, route: route)]) == [.possibleDuplicate, .ready])
    }

    @Test func testAdjacentWorkoutsDoNotOverlap() {
        #expect(statuses([entry(1_000, 2_000), entry(2_000, 3_000)]) == [.ready, .ready])
    }

    // MARK: - Overlap with the library

    /// The library comes first: a run it flags is no rival of the other runs.
    @Test func testTheLibraryIsComparedBeforeTheExport() {
        let library = [AppleHealthLibraryRunWindow(startSeconds: 1_000, endSeconds: 2_000)]
        #expect(statuses([entry(1_000, 2_000), entry(1_500, 2_500)], library: library) == [.duplicate, .possibleDuplicate])
        #expect(statuses([entry(1_900, 4_000), entry(3_000, 3_500)], library: library) == [.possibleDuplicate, .ready])
    }

    // MARK: - Cost of flagging

    /// The index must flag exactly what comparing every pair flags. Windows are
    /// crowded into a short span, with zero-length, touching, nested and
    /// shared-start windows,
    /// so the shortcuts are exercised far more often than a real export would.
    @Test func testFlaggingMatchesComparingEveryPair() {
        let generator = GKMersenneTwisterRandomSource(seed: 0x5EED)
        for _ in 0..<40 {
            let candidateCount = generator.nextInt(upperBound: 60)
            let libraryCount = generator.nextInt(upperBound: 30)
            var windows: [(Int64, Int64)] = []
            for _ in 0..<(candidateCount + libraryCount) {
                // Now and then repeat an earlier window exactly.
                if !windows.isEmpty, generator.nextInt(upperBound: 4) == 0 {
                    windows.append(windows[generator.nextInt(upperBound: windows.count)])
                    continue
                }
                let start = Int64(generator.nextInt(upperBound: 120))
                windows.append((start, start + Int64(max(0, generator.nextInt(upperBound: 50) - 10))))
            }
            let candidates = windows.prefix(candidateCount).enumerated().map { index, pair in
                AppleHealthWorkoutCandidate(
                    id: "\(index)",
                    sourceIndex: index,
                    window: window(pair.0, pair.1)
                )
            }
            let library = windows.dropFirst(candidateCount).map {
                AppleHealthLibraryRunWindow(startSeconds: $0.0, endSeconds: $0.1)
            }

            var flagged = candidates
            AppleHealthWorkoutCandidateBuilder.flagDuplicates(in: &flagged, existingLibraryRuns: library)
            let expected = flaggedByComparingEveryPair(candidates, library: library)

            #expect(flagged.map(\.status) == expected.map(\.status), "\(windows)")
        }
    }

    /// Chronologically separate workouts are not compared pair by pair. Every
    /// pair would be about 6.8 million comparisons here.
    @Test func testSeparateWorkoutsAreNotComparedPairwise() {
        var candidates: [AppleHealthWorkoutCandidate] = []
        var library: [AppleHealthLibraryRunWindow] = []
        for run in 0..<2_000 {
            let start = Int64(run) * 100
            // Every tenth run appears twice in the export.
            for _ in 0..<(run % 10 == 0 ? 2 : 1) {
                candidates.append(candidate(start, start + 60, index: candidates.count))
            }
            // A stored run between this one and the next.
            library.append(AppleHealthLibraryRunWindow(startSeconds: start + 70, endSeconds: start + 90))
        }

        let reads = AppleHealthWorkoutCandidateBuilder.flagDuplicates(
            in: &candidates,
            existingLibraryRuns: library
        )

        #expect(reads <= readBound(candidates: candidates.count, library: library.count))
        #expect(tally(candidates) == ["ready": 2_000, "possibleDuplicate": 200])
    }

    /// Workouts that all overlap one another are not compared pair by pair
    /// either. An untrusted export can be built this way, and walking the pairs
    /// that overlap would still be millions of comparisons here.
    @Test func testWorkoutsThatAllOverlapAreNotComparedPairwise() {
        var candidates: [AppleHealthWorkoutCandidate] = []
        var library: [AppleHealthLibraryRunWindow] = []
        for run in 0..<2_000 {
            let start = Int64(run)
            for _ in 0..<(run % 10 == 0 ? 2 : 1) {
                candidates.append(candidate(start, start + 1_000_000, index: candidates.count))
            }
            library.append(AppleHealthLibraryRunWindow(
                startSeconds: 5_000_000 + start,
                endSeconds: 6_000_000 + start
            ))
        }

        let reads = AppleHealthWorkoutCandidateBuilder.flagDuplicates(
            in: &candidates,
            existingLibraryRuns: library
        )

        #expect(reads <= readBound(candidates: candidates.count, library: library.count))
        #expect(tally(candidates) == ["ready": 1, "possibleDuplicate": 2_199])
    }

    private func candidate(_ start: Int64, _ end: Int64, index: Int) -> AppleHealthWorkoutCandidate {
        AppleHealthWorkoutCandidate(id: "\(index)", sourceIndex: index, window: window(start, end))
    }

    /// Two lookups and an insertion per candidate and an insertion per stored
    /// run, each a binary search and a walk of about log2 steps.
    private func readBound(candidates: Int, library: Int) -> Int {
        let searchLength = Int.bitWidth - (candidates + library).leadingZeroBitCount + 1
        return 2 * (3 * candidates + library) * searchLength
    }

    /// Candidates counted by status.
    private func tally(_ candidates: [AppleHealthWorkoutCandidate]) -> [String: Int] {
        Dictionary(grouping: candidates) { "\($0.status)" }.mapValues(\.count)
    }

    /// The definition flagging must reproduce: every candidate against every
    /// stored run, then every remaining candidate against every kept one.
    private func flaggedByComparingEveryPair(
        _ candidates: [AppleHealthWorkoutCandidate],
        library: [AppleHealthLibraryRunWindow]
    ) -> [AppleHealthWorkoutCandidate] {
        func overlap(_ lhs: AppleHealthLibraryRunWindow, _ rhs: AppleHealthLibraryRunWindow) -> Bool {
            lhs.startSeconds < rhs.endSeconds && rhs.startSeconds < lhs.endSeconds
        }
        var candidates = candidates
        let windows = candidates.map {
            AppleHealthLibraryRunWindow(startSeconds: $0.window.startSeconds, endSeconds: $0.window.endSeconds)
        }
        for index in candidates.indices {
            if library.contains(windows[index]) {
                candidates[index].status = .duplicate
            } else if library.contains(where: { overlap($0, windows[index]) }) {
                candidates[index].status = .possibleDuplicate
            }
        }
        // These candidates have neither a route nor heart rate.
        let longestFirst = candidates.indices.filter { candidates[$0].status == .ready }.sorted {
            let lhs = windows[$0].endSeconds - windows[$0].startSeconds
            let rhs = windows[$1].endSeconds - windows[$1].startSeconds
            return (-lhs, $0) < (-rhs, $1)
        }
        var kept: [AppleHealthLibraryRunWindow] = []
        for index in longestFirst {
            if kept.contains(where: { $0 == windows[index] || overlap($0, windows[index]) }) {
                candidates[index].status = .possibleDuplicate
            } else {
                kept.append(windows[index])
            }
        }
        return candidates
    }

    // MARK: - Shape

    @Test func testEmptyScanYieldsNoCandidates() {
        #expect(AppleHealthWorkoutCandidateBuilder.candidates(from: scan([])).isEmpty)
    }

    /// Identity is deterministic, unique per workout, and never the route path —
    /// which the export shares between two workouts.
    @Test func testIdentityIsDeterministicAndNotTheRoutePath() {
        let shared = "apple_health_export/workout-routes/route_1.gpx"
        let built = scan([entry(1_000, 2_000, route: shared), entry(3_000, 4_000, route: shared)])

        let first = AppleHealthWorkoutCandidateBuilder.candidates(from: built)
        let second = AppleHealthWorkoutCandidateBuilder.candidates(from: built)

        #expect(first.map(\.id) == second.map(\.id))
        #expect(first[0].id != first[1].id)
        #expect(!(first.contains { $0.id.contains(shared) }))
    }
}

@Suite struct AppleHealthWorkoutCandidateCaseTests {
    struct OverlapRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let libraryStart: Int64
        let libraryEnd: Int64
        let status: AppleHealthCandidateStatus
    }

    @Test(arguments: [
        OverlapRow(
            testDescription: "testDuplicateOfALibraryRunIsFlagged",
            libraryStart: 1_000, libraryEnd: 2_000, status: .duplicate
        ),
        OverlapRow(
            testDescription: "testLibraryOverlapThatIsNotExactIsAPossibleDuplicate",
            libraryStart: 1_500, libraryEnd: 2_500, status: .possibleDuplicate
        ),
        OverlapRow(
            testDescription: "testLibraryRunThatDoesNotOverlapLeavesTheCandidateReady",
            libraryStart: 2_000, libraryEnd: 3_000, status: .ready
        ),
    ])
    func libraryWindowOverlapStatus(_ row: OverlapRow) {
        let entry = AppleHealthExportScan.WorkoutEntry(
            window: AppleHealthWorkoutWindow(
                startSeconds: 1_000,
                endSeconds: 2_000,
                activityType: "HKWorkoutActivityTypeRunning",
                utcOffsetSeconds: 0
            ),
            statistics: [],
            routeArchivePath: nil
        )
        var candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: AppleHealthExportScan(workouts: [entry]))
        AppleHealthWorkoutCandidateBuilder.flagDuplicates(
            in: &candidates,
            existingLibraryRuns: [
                AppleHealthLibraryRunWindow(startSeconds: row.libraryStart, endSeconds: row.libraryEnd)
            ]
        )
        #expect(candidates[0].status == row.status)
    }
}
