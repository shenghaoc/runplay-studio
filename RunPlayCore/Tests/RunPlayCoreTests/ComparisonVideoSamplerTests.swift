import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ComparisonVideoSamplerTests {
    @Test func testDistanceEqualLengthRoutes() throws {
        let primary = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 300)
        let comparison = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 330, latOffset: 0.0001)
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)
        let pair = ComparisonPair(primary: primary, comparison: comparison)
        let sampler = ComparisonVideoSampler(
            pair: pair,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext,
            alignmentMode: .distance
        )
        let plan = try ComparisonVideoFramePlan.make(
            duration: .fifteenSeconds,
            policy: .unitTest,
            domainLength: sampler.domainLengthMeters,
            domain: .commonDistance
        )

        let first = sampler.sample(frameIndex: 0, plan: plan)
        #expect(abs(first.domainPositionMeters - 0) <= 1e-6)
        #expect(abs(first.primaryDistanceMeters - 0) <= 1e-3)
        #expect(abs(first.comparisonDistanceMeters - 0) <= 1e-3)

        let last = sampler.sample(frameIndex: plan.frameCount - 1, plan: plan)
        #expect(abs(last.domainPositionMeters - 2_000) <= 1e-6)
        #expect(abs(last.primaryDistanceMeters - 2_000) <= 1)
        #expect(abs(last.comparisonDistanceMeters - 2_000) <= 1)
        #expect(last.primaryElapsedSeconds != nil)
        #expect(last.comparisonElapsedSeconds != nil)
    }

    @Test func testDistanceUnequalRoutesClampToCommon() throws {
        let primary = makeWorkout(distanceMeters: 5_000, paceSecondsPerKm: 300)
        let comparison = makeWorkout(distanceMeters: 3_000, paceSecondsPerKm: 300, latOffset: 0.0001)
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)
        let sampler = ComparisonVideoSampler(
            pair: ComparisonPair(primary: primary, comparison: comparison),
            primaryContext: primaryContext,
            comparisonContext: comparisonContext,
            alignmentMode: .distance
        )
        #expect(abs(sampler.domainLengthMeters - 3_000) <= 1)
        let plan = try ComparisonVideoFramePlan(
            frameCount: 11,
            framesPerSecond: 10,
            domainLength: sampler.domainLengthMeters,
            domain: .commonDistance
        )
        let last = sampler.sample(frameIndex: 10, plan: plan)
        #expect(abs(last.domainPositionMeters - 3_000) <= 1e-6)
        #expect(last.primaryDistanceMeters <= 3_000 + 1)
    }

    @Test func testDistanceActivePaceDelta() throws {
        let primary = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 300)
        let comparison = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 360, latOffset: 0.0001)
        let sampler = ComparisonVideoSampler(
            pair: ComparisonPair(primary: primary, comparison: comparison),
            primaryContext: WorkoutAnalysisContext(workout: primary),
            comparisonContext: WorkoutAnalysisContext(workout: comparison),
            alignmentMode: .distance
        )
        let plan = try ComparisonVideoFramePlan(
            frameCount: 11,
            framesPerSecond: 10,
            domainLength: sampler.domainLengthMeters,
            domain: .commonDistance
        )
        let mid = sampler.sample(frameIndex: 5, plan: plan)
        // Frame 5 of 11 is the 1,000 m mark: 300 s for the primary, 360 s for
        // the comparison. Primary faster → negative pace delta.
        #expect(try abs(#require(mid.primaryActivePaceSecondsPerKm) - 300) <= 0.5)
        #expect(try abs(#require(mid.comparisonActivePaceSecondsPerKm) - 360) <= 0.5)
        #expect(try abs(#require(mid.activePaceDeltaSecondsPerKm) - (-60)) <= 0.5)
    }

    @Test func testRouteAwareUsesMappedDistances() throws {
        let primary = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 300)
        let comparison = makeWorkout(distanceMeters: 2_000, paceSecondsPerKm: 300, latOffset: 0.00005)
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)
        let aligner = ConstrainedDynamicTimeWarpingAligner()
        let snapshot = try aligner.align(
            primary: primary,
            comparison: comparison,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )
        // A pair that does not align must fail here, not skip the Route-Aware case.
        #expect(snapshot.availability.isAvailable, "Synthetic pair did not produce Route-Aware alignment")
        #expect(snapshot.totalAlignedDistanceMeters > 0)

        let sampler = ComparisonVideoSampler(
            pair: ComparisonPair(primary: primary, comparison: comparison),
            primaryContext: primaryContext,
            comparisonContext: comparisonContext,
            alignmentMode: .routeAware,
            snapshot: snapshot
        )
        let plan = try ComparisonVideoFramePlan(
            frameCount: 11,
            framesPerSecond: 10,
            domainLength: sampler.domainLengthMeters,
            domain: .alignedProgress
        )
        let first = sampler.sample(frameIndex: 0, plan: plan)
        let last = sampler.sample(frameIndex: 10, plan: plan)
        #expect(first.alignmentMode == .routeAware)
        #expect(first.alignmentBlockIndex != nil)
        #expect(
            abs(last.domainPositionMeters - snapshot.totalAlignedDistanceMeters) <= 1
        )
        #expect(last.spatialSeparationMeters != nil)
    }

    @Test func testFilenameBuilder() {
        let primary = makeWorkout(distanceMeters: 1_000, paceSecondsPerKm: 300)
        let comparison = makeWorkout(distanceMeters: 1_000, paceSecondsPerKm: 300, latOffset: 0.0001)
        let name = ExportFilenameBuilder.comparisonVideoReplayFilename(
            primary: primary,
            comparison: comparison
        )
        #expect(name.hasSuffix("-comparison-replay.mp4"))
        #expect(name.contains("-vs-"))
        #expect(!name.contains(primary.id.uuidString))
    }

    // MARK: - Fixtures

    private func makeWorkout(
        distanceMeters: Double,
        paceSecondsPerKm: Double,
        latOffset: Double = 0
    ) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var d = 0.0
        let step = 20.0
        let speed = 1000.0 / paceSecondsPerKm
        while d <= distanceMeters {
            let elapsed = d / speed
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: 37.7749 + latOffset + d / 111_000,
                longitude: -122.4194,
                distanceFromStartMeters: d,
                elapsedSeconds: elapsed,
                paceSecondsPerKilometer: paceSecondsPerKm,
                routeSegmentIndex: 0
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + step)
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Synthetic \(Int(distanceMeters))m"),
            routePoints: points
        )
    }
}
