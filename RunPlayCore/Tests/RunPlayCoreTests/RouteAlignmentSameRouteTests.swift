import Foundation
import GameplayKit
import Testing
@testable import RunPlayCore

/// Route-Aware comparison of runs on the same route: laps, a part of a longer
/// run, both directions, and the reason of a refusal. Every route is made up.
@Suite struct RouteAlignmentSameRouteTests {
    private let aligner = ConstrainedDynamicTimeWarpingAligner()

    private static let loop = [(0, 0), (600, 0), (600, 600), (0, 600), (0, 0)]
    private static let outAndBack = [(0, 0), (0, 3_000), (0, 0)]

    // MARK: - A part of the longer run

    @Test(arguments: [true, false])
    func testOneLapMatchesTheFirstOfTwoLaps(longerIsPrimary: Bool) throws {
        let twoLaps = run(Self.loop + Self.loop.dropFirst())
        let oneLap = run(Self.loop, eastOffset: 5)
        let snapshot = try align(twoLaps, oneLap, longerIsPrimary: longerIsPrimary)

        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 0, to: 2_400)
        // The coverage of the longer run is shown, but only the shorter counts.
        let diagnostics = snapshot.diagnostics
        let coverage = [diagnostics.primaryCoverageFraction, diagnostics.comparisonCoverageFraction]
        #expect(abs((coverage.min() ?? 0) - 0.5) < 0.02)
        #expect((coverage.max() ?? 0) > 0.98)
        let start = DisplayFormatter.formatDecimal(0, fractionDigits: 2)
        let end = DisplayFormatter.formatKilometers(2_400, fractionDigits: 2)
        #expect(diagnostics.matchedPartLabel == coreLocalized("Matched \(start) to \(end) of the longer run"))
    }

    /// Laps that fit better than the first one by less than the tolerance do
    /// not replace it.
    @Test func testTheFirstLapWinsWhenALaterLapFitsSlightlyBetter() throws {
        let firstLap = Self.loop.map { ($0.0 + 6, $0.1) }
        let snapshot = try align(run(firstLap + Self.loop), run(Self.loop))
        #expect(snapshot.availability.isAvailable)
        try expectMatchedPart(snapshot, from: 0, to: 2_400)
    }

    /// The recording gap leaves less than the minimum distance of the first
    /// part, so the next part that fits is used.
    @Test(arguments: [true, false])
    func testALaterPartIsUsedWhenTheFirstOneHasAGap(longerIsPrimary: Bool) throws {
        var longer = run([(0, 0), (0, 500), (0, 0), (0, 500)])
        longer.routePoints = longer.routePoints.compactMap { point in
            guard !(200.0..<300).contains(point.distanceFromStartMeters) else { return nil }
            var point = point
            point.routeSegmentIndex = point.distanceFromStartMeters < 200 ? 0 : 1
            return point
        }
        let snapshot = try align(longer, run([(0, 0), (0, 500)]), longerIsPrimary: longerIsPrimary)
        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 1_000, to: 1_500)
    }

    @Test(arguments: [true, false])
    func testOutOnlyMatchesTheFirstHalfOfOutAndBack(longerIsPrimary: Bool) throws {
        let snapshot = try align(
            run(Self.outAndBack), run([(0, 0), (0, 3_000)], eastOffset: 5), longerIsPrimary: longerIsPrimary
        )
        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 0, to: 3_000)
    }

    /// The way back runs over the same ground, so only the heading tells the
    /// two halves apart.
    @Test func testBackOnlyMatchesTheSecondHalfOfOutAndBack() throws {
        let snapshot = try align(run(Self.outAndBack), run([(0, 3_000), (0, 0)], eastOffset: 5))
        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 3_000, to: 6_000)
    }

    @Test(arguments: [true, false])
    func testAShorterRunMatchesTheMiddleAndItsClocksStartThere(longerIsPrimary: Bool) throws {
        let longer = run([(0, 0), (0, 3_000), (3_000, 3_000)], metersPerSecond: 2.5)
        let shorter = run([(5, 2_000), (5, 3_000), (1_500, 3_000)], metersPerSecond: 3)
        let snapshot = try align(longer, shorter, longerIsPrimary: longerIsPrimary)
        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 2_000, to: 4_500)

        let primary = longerIsPrimary ? longer : shorter
        let comparison = longerIsPrimary ? shorter : longer
        let clocks = { (progress: Double) in
            let metrics = RouteAlignmentMetricsService().metrics(
                atAlignedProgress: progress, snapshot: snapshot, primary: primary, comparison: comparison,
                primaryContext: WorkoutAnalysisContext(workout: primary),
                comparisonContext: WorkoutAnalysisContext(workout: comparison)
            )
            let pair = [metrics.primaryElapsedSeconds ?? -1, metrics.comparisonElapsedSeconds ?? -1]
            return longerIsPrimary ? pair : pair.reversed()
        }
        #expect(clocks(0) == [0, 0])
        let end = clocks(snapshot.totalAlignedDistanceMeters)
        #expect(abs(end[0] - 2_500 / 2.5) < 20)
        #expect(abs(end[1] - 2_500 / 3) < 20)
    }

    /// The longer run starts 850 m earlier, which is more than an unmatched
    /// start may be. The whole-route match hides the rest in warp steps and is
    /// only limited, so the part is used. The first budget has no room for it.
    @Test func testAPartReplacesALimitedWholeMatch() throws {
        let longer = run([(-850, 0), (0, 0), (0, 3_000)])
        let shorter = run([(0, 0), (0, 3_000)])
        let wholeOnly = try align(longer, shorter, policy: RouteAlignmentPolicy(maximumBandCells: 20_000))
        #expect(wholeOnly.availability == .available(.limited))
        #expect(wholeOnly.diagnostics.longerRunMatchedRangeMeters == nil)

        let snapshot = try align(longer, shorter)
        #expect(snapshot.availability == .available(.excellent))
        try expectMatchedPart(snapshot, from: 850, to: 3_850)
    }

    // MARK: - Whole routes

    @Test(arguments: [0.0, 4])
    func testEqualRunsAreMatchedToTheirEnds(noise: Double) throws {
        let snapshot = try align(run(Self.loop), run(Self.loop, noiseMeters: noise, seed: 1))
        #expect(snapshot.availability == .available(.excellent))
        #expect(snapshot.diagnostics.longerRunMatchedRangeMeters == nil)
        #expect(snapshot.diagnostics.matchedPartLabel == nil)
        #expect(snapshot.diagnostics.primaryCoverageFraction > 0.99)
        #expect(snapshot.diagnostics.comparisonCoverageFraction > 0.99)
    }

    @Test func testARealUnmatchedEndStaysUnmatched() throws {
        let straight = run([(0, 0), (0, 3_200)])
        let turnsOff = run([(0, 0), (0, 3_000), (200, 3_000)])
        let snapshot = try align(straight, turnsOff)
        #expect(snapshot.availability.isAvailable)
        #expect(snapshot.diagnostics.primaryUnmatchedSuffixMeters >= 100)
        #expect(snapshot.diagnostics.comparisonUnmatchedSuffixMeters >= 100)
        #expect(snapshot.diagnostics.p90SpatialSeparationMeters < 20)
    }

    /// An unmatched start is longer than a warp run may be. It is not a warp,
    /// and it is in neither the coverage nor the clocks.
    @Test func testAnUnmatchedStartIsNotAWarp() throws {
        let snapshot = try align(run([(0, 0), (0, 4_000)]), run([(0, 260), (0, 4_000)]))
        #expect(snapshot.availability == .available(.excellent))
        #expect(snapshot.diagnostics.maximumConsecutiveWarpRun <= 1)
        #expect(abs(snapshot.diagnostics.primaryUnmatchedPrefixMeters - 260) <= 20)
        #expect(snapshot.blocks.first?.anchors.first?.comparisonDistanceMeters == 0)
    }

    /// The first run stops 60 m short of its start, and the second one starts
    /// there and runs to the end. Both orders of an out-and-back route cost the
    /// direction probe about the same, so this is enough to make it answer
    /// "opposite".
    @Test(arguments: [UInt64(1), 2, 3])
    func testNoisyOutAndBackRunsInTheSameDirectionAreNotOpposite(seed: UInt64) throws {
        let first = run([(0, 0), (0, 3_000), (0, 60)], noiseMeters: 6, seed: seed)
        let second = run([(0, 60), (0, 3_000), (0, 0)], noiseMeters: 6, seed: seed + 100)
        let samples = try RouteAlignmentSampleBuilder().build(primary: first, comparison: second)
        let probeAnswer = aligner.detectDirection(
            primary: samples.primary, comparison: samples.comparison, policy: .default, isCancelled: { false }
        )
        #expect(probeAnswer == .opposite)

        let snapshot = try align(first, second)
        #expect(snapshot.availability == .available(.excellent))
        #expect(snapshot.diagnostics.detectedDirection == .same)
    }

    // MARK: - Refusals

    /// Rows: one lap each, two laps against one, and a loop whose two sides
    /// are close enough to pass the separation limits.
    @Test(arguments: [(600, 600, 1), (600, 600, 2), (60, 1_200, 1)])
    func testALoopInTheOppositeDirectionIsRefused(width: Int, height: Int, laps: Int) throws {
        let loop = [(0, 0), (width, 0), (width, height), (0, height), (0, 0)]
        let lapped = loop + (1..<laps).flatMap { _ in loop.dropFirst() }
        let snapshot = try align(run(lapped), run(loop.reversed()))
        #expect(snapshot.availability == .unavailable(.oppositeDirection))
        #expect(snapshot.diagnostics.detectedDirection == .opposite)
    }

    /// Rows: about equal lengths, and one clearly longer.
    @Test(arguments: [2_400, 6_000])
    func testDifferentRoutesAreTooFarApart(length: Int) throws {
        let snapshot = try align(run(Self.loop), run([(0, 0), (-length, 0)]))
        #expect(snapshot.availability == .unavailable(.routesTooFarApart))
    }

    @Test func testTheSameLoopFromAnotherStartSaysSo() throws {
        let rotated = [(600, 600), (0, 600), (0, 0), (600, 0), (600, 600)]
        let snapshot = try align(run(Self.loop), run(rotated))
        #expect(snapshot.availability == .unavailable(.ambiguousGeometry))
    }

    @Test func testAPartNeedsItsWholeMatrixInTheCellBudget() throws {
        let snapshot = try align(
            run(Self.loop + Self.loop.dropFirst()), run(Self.loop),
            policy: RouteAlignmentPolicy(maximumBandCells: 20_000)
        )
        #expect(snapshot.availability == .unavailable(.resourceLimit))
    }

    // MARK: - Helpers

    private func align(
        _ longer: RunWorkout, _ shorter: RunWorkout, longerIsPrimary: Bool = true,
        policy: RouteAlignmentPolicy = .default
    ) throws -> RouteAlignmentSnapshot {
        let primary = longerIsPrimary ? longer : shorter
        let comparison = longerIsPrimary ? shorter : longer
        return try aligner.align(
            primary: primary, comparison: comparison,
            primaryContext: WorkoutAnalysisContext(workout: primary),
            comparisonContext: WorkoutAnalysisContext(workout: comparison),
            policy: policy
        )
    }

    private func expectMatchedPart(
        _ snapshot: RouteAlignmentSnapshot, from start: Double, to end: Double,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let range = try #require(snapshot.diagnostics.longerRunMatchedRangeMeters, sourceLocation: sourceLocation)
        #expect(abs(range.lowerBound - start) <= 40, "starts at \(range.lowerBound)", sourceLocation: sourceLocation)
        #expect(abs(range.upperBound - end) <= 40, "ends at \(range.upperBound)", sourceLocation: sourceLocation)
    }

    /// A run along straight lines between corners in metres east and north,
    /// with a point every 10 m and seeded noise on both axes.
    private func run(
        _ corners: some Sequence<(Int, Int)>, eastOffset: Double = 0, noiseMeters: Double = 0, seed: UInt64 = 0,
        metersPerSecond: Double = 3
    ) -> RunWorkout {
        let noise = GKMersenneTwisterRandomSource(seed: seed)
        let jitter = { Double(noise.nextUniform() * 2 - 1) * noiseMeters }
        let corners = corners.map { (east: Double($0.0), north: Double($0.1)) }
        var points: [RoutePoint] = []
        var travelled = 0.0
        func add(east: Double, north: Double) {
            let elapsed = travelled / metersPerSecond
            points.append(RoutePoint(
                timestamp: RouteGroupingFixtures.epoch.addingTimeInterval(elapsed),
                latitude: RouteGroupingFixtures.baseLatitude
                    + (north + jitter()) / RouteGroupingFixtures.metersPerDegreeLatitude,
                longitude: RouteGroupingFixtures.baseLongitude
                    + (east + eastOffset + jitter()) / RouteGroupingFixtures.metersPerDegreeLongitude,
                distanceFromStartMeters: travelled,
                elapsedSeconds: elapsed
            ))
        }
        for (start, end) in zip(corners, corners.dropFirst()) {
            let length = hypot(end.east - start.east, end.north - start.north)
            guard length > 0 else { continue }
            for along in stride(from: 0, to: length, by: 10) {
                add(
                    east: start.east + (end.east - start.east) * along / length,
                    north: start.north + (end.north - start.north) * along / length
                )
                travelled += min(10, length - along)
            }
        }
        if let last = corners.last { add(east: last.east, north: last.north) }
        return RunWorkout(routePoints: points)
    }
}
