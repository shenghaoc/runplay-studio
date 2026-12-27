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
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000, activityType: "HKWorkoutActivityTypeCycling"),
            entry(1_000, 2_000),
            entry(1_500, 2_500, activityType: "HKWorkoutActivityTypeWalking"),
        ]))
        #expect(candidates.count == 1)
        #expect(candidates[0].status == .ready)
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

    @Test func testExactDuplicateFlagsBoth() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000),
            entry(1_000, 2_000),
        ]))

        for candidate in candidates {
            #expect(candidate.status == .duplicate)
        }
        // Different identities for the two.
        #expect(candidates[0].id != candidates[1].id)
    }

    @Test func testPartialOverlapIsAPossibleDuplicate() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000),
            entry(1_500, 2_500),
        ]))

        #expect(candidates.map(\.status) == [.possibleDuplicate, .possibleDuplicate])
    }

    @Test func testAdjacentWorkoutsDoNotOverlap() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan([
            entry(1_000, 2_000),
            entry(2_000, 3_000),
        ]))

        #expect(candidates.map(\.status) == [.ready, .ready])
    }

    // MARK: - Overlap with the library

    @Test func testAnExactLibraryMatchOutranksAnOverlapInTheExport() {
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(
            from: scan([entry(1_000, 2_000), entry(1_500, 2_500)]),
            existingLibraryRuns: [AppleHealthLibraryRunWindow(startSeconds: 1_000, endSeconds: 2_000)]
        )

        #expect(candidates.map(\.status) == [.duplicate, .possibleDuplicate])
    }

    // MARK: - Cost of flagging

    /// Flagging compares only windows that can match, and must flag exactly
    /// what comparing every pair flags. Windows are crowded into a short span,
    /// with zero-length, reversed, touching, nested and shared-start windows,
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
                windows.append((start, start + Int64(generator.nextInt(upperBound: 50)) - 10))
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
            // A stored run that overlaps this one's last ten seconds.
            library.append(AppleHealthLibraryRunWindow(startSeconds: start + 50, endSeconds: start + 90))
        }

        let reads = AppleHealthWorkoutCandidateBuilder.flagDuplicates(
            in: &candidates,
            existingLibraryRuns: library
        )

        #expect(reads <= readBound(candidates: candidates.count, library: library.count))
        #expect(
            tally(candidates) == [
            "duplicate": 400,
            "possibleDuplicate": 1_800,
        ]
        )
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
                startSeconds: 500_000 + start,
                endSeconds: 600_000 + start
            ))
        }

        let reads = AppleHealthWorkoutCandidateBuilder.flagDuplicates(
            in: &candidates,
            existingLibraryRuns: library
        )

        #expect(reads <= readBound(candidates: candidates.count, library: library.count))
        #expect(
            tally(candidates) == [
            "duplicate": 400,
            "possibleDuplicate": 1_800,
        ]
        )
    }

    private func candidate(_ start: Int64, _ end: Int64, index: Int) -> AppleHealthWorkoutCandidate {
        AppleHealthWorkoutCandidate(id: "\(index)", sourceIndex: index, window: window(start, end))
    }

    /// Two binary searches per candidate, each reading about log2 of the windows
    /// it searches and then one end.
    private func readBound(candidates: Int, library: Int) -> Int {
        let searchLength = Int.bitWidth - (candidates + library).leadingZeroBitCount + 1
        return 2 * candidates * searchLength
    }

    /// Candidates counted by status.
    private func tally(_ candidates: [AppleHealthWorkoutCandidate]) -> [String: Int] {
        Dictionary(grouping: candidates) { "\($0.status)" }.mapValues(\.count)
    }

    /// The definition flagging must reproduce: every pair of candidates, then
    /// every candidate against every stored run.
    private func flaggedByComparingEveryPair(
        _ candidates: [AppleHealthWorkoutCandidate],
        library: [AppleHealthLibraryRunWindow]
    ) -> [AppleHealthWorkoutCandidate] {
        func match(
            _ start: Int64, _ end: Int64, _ otherStart: Int64, _ otherEnd: Int64
        ) -> AppleHealthCandidateStatus? {
            if start == otherStart, end == otherEnd { return .duplicate }
            if start < otherEnd, otherStart < end { return .possibleDuplicate }
            return nil
        }
        // An exact match outranks an overlap; a weaker match never downgrades.
        func raise(_ candidate: inout AppleHealthWorkoutCandidate, to status: AppleHealthCandidateStatus) {
            if status == .duplicate || candidate.status == .ready {
                candidate.status = status
            }
        }
        var candidates = candidates
        for first in candidates.indices {
            for second in candidates.indices where second > first {
                let lhs = candidates[first].window
                let rhs = candidates[second].window
                guard let status = match(
                    lhs.startSeconds, lhs.endSeconds, rhs.startSeconds, rhs.endSeconds
                ) else { continue }
                raise(&candidates[first], to: status)
                raise(&candidates[second], to: status)
            }
        }
        for index in candidates.indices {
            for run in library {
                let window = candidates[index].window
                guard let status = match(
                    window.startSeconds, window.endSeconds, run.startSeconds, run.endSeconds
                ) else { continue }
                raise(&candidates[index], to: status)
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
        let candidates = AppleHealthWorkoutCandidateBuilder.candidates(
            from: AppleHealthExportScan(workouts: [entry]),
            existingLibraryRuns: [
                AppleHealthLibraryRunWindow(startSeconds: row.libraryStart, endSeconds: row.libraryEnd)
            ]
        )
        #expect(candidates[0].status == row.status)
    }
}
