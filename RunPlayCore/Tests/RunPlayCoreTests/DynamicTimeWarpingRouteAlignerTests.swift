import GameplayKit
import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite struct DynamicTimeWarpingRouteAlignerTests {
    private let aligner = ConstrainedDynamicTimeWarpingAligner()
    private let policy = RouteAlignmentPolicy.default

    @Test func testIdenticalRoutesProduceAvailableHighQualityAlignment() throws {
        let workout = makeLinearWorkout(distanceMeters: 4_000, stepMeters: 20, lat: 37.77, lon: -122.42)
        let snapshot = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout),
            policy: policy
        )
        guard case .available(let quality) = snapshot.availability else {
            Issue.record("Expected available, got \(snapshot.availability)"); return
        }
        #expect([RouteAlignmentQuality.excellent, .good].contains(quality))
        #expect(snapshot.diagnostics.primaryCoverageFraction > 0.85)
        #expect(snapshot.diagnostics.medianSpatialSeparationMeters < 25)
        #expect(snapshot.totalAlignedDistanceMeters > 2_000)
        #expect(!snapshot.blocks.isEmpty)
        assertMonotonic(snapshot)
        assertFiniteDiagnostics(snapshot.diagnostics)
    }

    @Test func testDifferentSampleRatesStillAlign() throws {
        let dense = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 10)
        let sparse = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 40)
        let snapshot = try aligner.align(
            primary: dense,
            comparison: sparse,
            primaryContext: WorkoutAnalysisContext(workout: dense),
            comparisonContext: WorkoutAnalysisContext(workout: sparse),
            policy: policy
        )
        #expect(snapshot.availability.isAvailable)
        assertMonotonic(snapshot)
    }

    @Test func testModestPrefixOffsetStillAligns() throws {
        // Comparison starts ~80 m further along the same line (shared geography,
        // different start). Route-Aware should still produce an available mapping.
        let base = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        let offset = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20, startOffsetMeters: 80)
        let snapshot = try aligner.align(
            primary: base,
            comparison: offset,
            primaryContext: WorkoutAnalysisContext(workout: base),
            comparisonContext: WorkoutAnalysisContext(workout: offset),
            policy: policy
        )
        #expect(
            snapshot.availability.isAvailable,
            "availability=\(snapshot.availability) coverage=\(snapshot.diagnostics.primaryCoverageFraction)/\(snapshot.diagnostics.comparisonCoverageFraction)"
        )
        #expect(snapshot.totalAlignedDistanceMeters > 2_000)
    }

    @Test func testOppositeDirectionIsUnavailable() throws {
        let forward = makeLinearWorkout(distanceMeters: 2_500, stepMeters: 20)
        let reverse = reverseWorkout(forward)
        let snapshot = try aligner.align(
            primary: forward,
            comparison: reverse,
            primaryContext: WorkoutAnalysisContext(workout: forward),
            comparisonContext: WorkoutAnalysisContext(workout: reverse),
            policy: policy
        )
        guard case .unavailable(let reason) = snapshot.availability else {
            Issue.record("Expected unavailable for opposite direction"); return
        }
        #expect(reason == .oppositeDirection)
        #expect(snapshot.diagnostics.detectedDirection == .opposite)
    }

    // MARK: - End-to-end snapshots
    //
    // These run the production aligner end to end and check the behaviour of
    // the resulting snapshots. `RouteAlignmentDtwTests` checks the path solve
    // itself. Every fixture is deterministic: fixed geometry or seeded
    // sampled noise, never wall-clock or system randomness.

    @Test func testSnapshotForGPSNoise() throws {
        let clean = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        let alternating = makeNoisyWorkout(from: clean, noiseMeters: 4)
        let noisy = try alignSnapshot("alternating-noise", primary: clean, comparison: alternating)
        #expect(noisy.availability.isAvailable)
        assertPinnedSnapshot(
            "alternating-noise", noisy,
            quality: .excellent, anchorsPerBlock: [136], totalAlignedDistanceMeters: 2_700
        )

        // More noise lowers the quality but keeps one block over the route.
        let seeded: [(seed: UInt64, amplitude: Double, quality: RouteAlignmentQuality,
                      anchors: [Int], total: Double)] = [
            (1, 3, .excellent, [136], 2_700),
            (2, 12, .excellent, [136], 2_700),
            (3, 45, .good, [137], 2_720),
        ]
        for fixture in seeded {
            let name = "seeded-noise-\(fixture.seed)"
            let snapshot = try alignSnapshot(
                name,
                primary: clean,
                comparison: makePinnedNoisyWorkout(
                    from: clean, noiseMeters: fixture.amplitude, seed: fixture.seed
                )
            )
            assertPinnedSnapshot(
                name, snapshot,
                quality: fixture.quality, anchorsPerBlock: fixture.anchors,
                totalAlignedDistanceMeters: fixture.total
            )
        }
    }

    /// Checks one snapshot's availability, block structure and aligned
    /// distance.
    private func assertPinnedSnapshot(
        _ name: String,
        _ snapshot: RouteAlignmentSnapshot,
        quality: RouteAlignmentQuality,
        anchorsPerBlock: [Int],
        totalAlignedDistanceMeters: Double,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(snapshot.availability == .available(quality), "\(name): availability", sourceLocation: sourceLocation)
        #expect(
            snapshot.blocks.map(\.anchors.count) == anchorsPerBlock,
            "\(name): anchors per block",
            sourceLocation: sourceLocation
        )
        #expect(
            snapshot.totalAlignedDistanceMeters == totalAlignedDistanceMeters,
            "\(name): totalAlignedDistanceMeters",
            sourceLocation: sourceLocation
        )
        #expect(
            snapshot.diagnostics.matchedBlockCount == anchorsPerBlock.count,
            "\(name): matchedBlockCount",
            sourceLocation: sourceLocation
        )
    }

    @Test func testSnapshotForUnrelatedRoutes() throws {
        // Far enough apart that the shared local projection is rejected.
        let west = makeLinearWorkout(distanceMeters: 2_500, stepMeters: 20, lat: 37.77, lon: -122.42)
        let east = makeLinearWorkout(distanceMeters: 2_500, stepMeters: 20, lat: 40.71, lon: -74.00)
        let continental = try alignSnapshot("continental", primary: west, comparison: east)
        #expect(continental.availability.unavailableReason == .unsupportedGeographicExtent)
    }

    // Same city, parallel streets: rejected by separation, not by extent.
    // Rows, one per rule of the direction probe that returns `.same`:
    // - 200 m apart: the forward ordered cost is far below the reversed cost,
    //   so the cost ratio decides.
    // - 5,000 m apart (more than the 3,000 m route length): the two costs are
    //   within the ratio, so the heading agreement decides.
    @Test(arguments: [200.0, 5_000.0])
    func testSnapshotForParallelRoutes(offset: Double) throws {
        let base = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        let parallel = makeParallelWorkout(
            distanceMeters: 3_000,
            stepMeters: 20,
            lateralOffsetMeters: offset
        )
        let snapshot = try alignSnapshot("parallel-\(offset)", primary: base, comparison: parallel)
        #expect(snapshot.availability.unavailableReason == .routesTooFarApart, "offset \(offset)")
        #expect(snapshot.diagnostics.detectedDirection == .same, "offset \(offset)")
    }

    @Test func testSnapshotForRecordingGapsProducingMultipleBlocks() throws {
        let twoSegments = makeGappedWorkout(segmentDistances: [1_500, 1_500])
        let paired = try alignSnapshot(
            "gapped-vs-gapped",
            primary: twoSegments,
            comparison: twoSegments
        )
        #expect(paired.blocks.count == 2)
        #expect(paired.diagnostics.matchedBlockCount == 2)

        let continuous = makeLinearWorkout(distanceMeters: 3_050, stepMeters: 20)
        let mixed = try alignSnapshot(
            "gapped-vs-continuous",
            primary: continuous,
            comparison: twoSegments
        )
        #expect(mixed.blocks.count >= 2)

        let threeSegments = makeGappedWorkout(
            segmentDistances: [1_200, 900, 1_100],
            gapMeters: 120
        )
        let triple = try alignSnapshot(
            "three-segments",
            primary: threeSegments,
            comparison: threeSegments
        )
        #expect(triple.blocks.count == 3)
    }

    @Test func testSnapshotForAmbiguousDirection() throws {
        // The same loop, started a quarter of the way around.
        let loop = makeSquareLoopWorkout(sideMeters: 500, stepMeters: 20, startFraction: 0)
        let rotated = makeSquareLoopWorkout(sideMeters: 500, stepMeters: 20, startFraction: 0.25)

        // Default policy: ambiguous geometry that never becomes available.
        let rejected = try alignSnapshot("ambiguous-loop", primary: loop, comparison: rotated)
        #expect(rejected.diagnostics.detectedDirection == .ambiguous)
        #expect(!rejected.availability.isAvailable)

        // Permissive policy: ambiguous geometry that survives classification and
        // therefore carries the ambiguity warning.
        let permissive = RouteAlignmentPolicy(
            bandWidthFraction: 0.5,
            maximumUnmatchedPrefixSuffixMeters: 2_000,
            maximumUnmatchedPrefixSuffixFraction: 0.5,
            maximumConsecutiveWarpSteps: 400,
            minimumCoverageFraction: 0.4,
            goodMedianSeparationMeters: 800,
            acceptableMedianSeparationMeters: 1_000,
            goodP90SeparationMeters: 4_000,
            maximumAcceptedP90SeparationMeters: 5_000,
            goodCoverageFraction: 0.4,
            maximumAcceptedWarpFraction: 0.95
        )
        let accepted = try alignSnapshot(
            "ambiguous-available-loop",
            primary: loop,
            comparison: rotated,
            policy: permissive
        )
        #expect(accepted.diagnostics.detectedDirection == .ambiguous)
        #expect(accepted.availability.isAvailable)
        #expect(
            accepted.diagnostics.warnings == ["Route geometry is somewhat ambiguous; treat local deltas cautiously."]
        )
    }

    // Tiny budget: the sample builder refuses before any solve. Rows: the
    // zero-budget boundary, and the largest budget of the old sweep.
    @Test(arguments: [0, 512])
    func testSnapshotForBuilderResourceLimit(cells: Int) throws {
        let workout = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        let snapshot = try alignSnapshot(
            "builder-band-cells-\(cells)",
            primary: workout,
            comparison: workout,
            policy: RouteAlignmentPolicy(maximumBandCells: cells)
        )
        #expect(snapshot.availability.unavailableReason == .resourceLimit)
        #expect(snapshot.diagnostics.primarySampleCount == 0)
    }

    @Test func testSnapshotForSolverResourceLimit() throws {
        let workout = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        // Budget tuned so the builder estimate passes and the wide open-ended
        // band inside the solve is what exceeds it.
        let solverLimited = try alignSnapshot(
            "solver-band-cells",
            primary: workout,
            comparison: workout,
            policy: RouteAlignmentPolicy(
                maximumUnmatchedPrefixSuffixMeters: 2_000,
                maximumUnmatchedPrefixSuffixFraction: 0.5,
                maximumBandCells: 10_000
            )
        )
        #expect(solverLimited.availability.unavailableReason == .resourceLimit)
        #expect(solverLimited.diagnostics.primarySampleCount > 0)
    }

    @Test func testSnapshotIsIdenticalWhenRepeated() throws {
        let base = makeLinearWorkout(distanceMeters: 2_200, stepMeters: 20)
        let noisy = makeSeededNoisyWorkout(from: base, noiseMeters: 6, seed: 99)
        let first = try alignSnapshot("repeat-1", primary: base, comparison: noisy)
        let second = try alignSnapshot("repeat-2", primary: base, comparison: noisy)
        #expect(first == second, "repeated production alignment must be identical")
    }

    /// The aligner does not poll cancellation per dynamic-programming cell.
    /// What must hold is that flipping the
    /// token at *any* observation point — including the one immediately after the
    /// engine solve returns — yields `.unavailable(.cancelled)` and never an
    /// available snapshot.
    @Test func testCancellationAfterNativeWorkNeverPublishesAnAvailableResult() throws {
        let workout = makeLinearWorkout(distanceMeters: 1_400, stepMeters: 20)
        let context = WorkoutAnalysisContext(workout: workout)

        let probe = CancellationProbe(cancelAfter: Int.max)
        let uncancelled = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: context,
            comparisonContext: context,
            policy: policy,
            isCancelled: { probe.observe() }
        )
        #expect(uncancelled.availability.isAvailable, "baseline must complete")
        let totalObservations = probe.observationCount
        // Guards against the sweep silently shrinking to a couple of call sites.
        #expect(totalObservations > 50, "cancellation observation points")

        for threshold in 0..<totalObservations {
            let counted = CancellationProbe(cancelAfter: threshold)
            let snapshot = try aligner.align(
                primary: workout,
                comparison: workout,
                primaryContext: context,
                comparisonContext: context,
                policy: policy,
                isCancelled: { counted.observe() }
            )
            #expect(
                snapshot.availability == .unavailable(.cancelled),
                "cancelling at observation \(threshold) of \(totalObservations)"
            )
            #expect(snapshot.blocks.isEmpty, "cancelled snapshot must expose no blocks")
        }

        // Never cancelling reproduces the baseline exactly.
        let neverCancelled = CancellationProbe(cancelAfter: totalObservations)
        let repeated = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: context,
            comparisonContext: context,
            policy: policy,
            isCancelled: { neverCancelled.observe() }
        )
        #expect(repeated == uncancelled)
    }

    @Test func testSnapshotAtMaximumSampleCount() throws {
        // 39,980 m at the 20 m preferred interval resamples to exactly
        // `maximumSamplesPerRoute` alignment samples on each route.
        let dense = makeLinearWorkout(distanceMeters: 39_980, stepMeters: 20)
        let snapshot = try alignSnapshot("maximum-samples", primary: dense, comparison: dense)
        #expect(snapshot.diagnostics.primarySampleCount == policy.maximumSamplesPerRoute)
        #expect(snapshot.diagnostics.comparisonSampleCount == policy.maximumSamplesPerRoute)
        #expect(snapshot.availability.isAvailable)
    }

    /// `classify` compares the aligned distance with
    /// `minimumAlignedDistanceMeters` first. The same identical pair is on
    /// each side of that one rule. The band, warp, penalty and open-end policy
    /// inputs are kernel inputs, and `RouteAlignmentDtwTests` tests them.
    @Test func testMinimumAlignedDistancePolicyDecidesAvailability() throws {
        let base = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)

        // Boundary: a zero minimum accepts any aligned distance.
        let accepted = try alignSnapshot(
            "min-aligned-zero",
            primary: base,
            comparison: base,
            policy: RouteAlignmentPolicy(minimumAlignedDistanceMeters: 0)
        )
        #expect(accepted.availability.isAvailable, "availability=\(accepted.availability)")

        // A minimum above the route length rejects for that reason alone.
        let rejected = try alignSnapshot(
            "min-aligned-huge",
            primary: base,
            comparison: base,
            policy: RouteAlignmentPolicy(minimumAlignedDistanceMeters: 100_000)
        )
        #expect(rejected.availability == .unavailable(.insufficientMatchedDistance))
    }

    /// One row of the old policy sweep ("warp-0" against the shifted route):
    /// the boundary value 0 of `maximumConsecutiveWarpSteps`. The comparison
    /// starts 12 m further along the line, so the path opens with one
    /// primary-only step. The kernel does not apply the consecutive-warp limit
    /// to the open prefix, so the run of 1 is above the limit of 0 while the
    /// warp fraction stays far below `maximumAcceptedWarpFraction`: only the
    /// second operand of the warp rule in `classify` rejects this pair.
    @Test func testZeroConsecutiveWarpLimitRejectsAnOpenPrefixStep() throws {
        let base = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 20)
        let shifted = makeLinearWorkout(distanceMeters: 3_000, stepMeters: 25, startOffsetMeters: 12)
        let snapshot = try alignSnapshot(
            "warp-0/shifted",
            primary: base,
            comparison: shifted,
            policy: RouteAlignmentPolicy(maximumConsecutiveWarpSteps: 0)
        )
        #expect(snapshot.availability == .unavailable(.excessiveWarping))
        #expect(snapshot.diagnostics.maximumConsecutiveWarpRun > 0)
    }

    // MARK: - Alignment helper

    /// Runs the production aligner over the inputs with fresh analysis
    /// contexts and returns its snapshot. `name` labels the case at the call
    /// site.
    @discardableResult
    private func alignSnapshot(
        _ name: String,
        primary: RunWorkout,
        comparison: RunWorkout,
        policy customPolicy: RouteAlignmentPolicy? = nil
    ) throws -> RouteAlignmentSnapshot {
        let effectivePolicy = customPolicy ?? policy
        let primaryContext = WorkoutAnalysisContext(workout: primary)
        let comparisonContext = WorkoutAnalysisContext(workout: comparison)

        return try aligner.align(
            primary: primary,
            comparison: comparison,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext,
            policy: effectivePolicy
        )
    }

    // MARK: - Helpers

    private func assertMonotonic(_ snapshot: RouteAlignmentSnapshot) {
        for block in snapshot.blocks {
            var lastP = -1.0
            var lastC = -1.0
            var lastA = -1.0
            for anchor in block.anchors {
                #expect(anchor.primaryDistanceMeters >= lastP - 1e-6)
                #expect(anchor.comparisonDistanceMeters >= lastC - 1e-6)
                #expect(anchor.alignedProgressMeters >= lastA - 1e-6)
                lastP = anchor.primaryDistanceMeters
                lastC = anchor.comparisonDistanceMeters
                lastA = anchor.alignedProgressMeters
            }
        }
    }

    private func assertFiniteDiagnostics(_ d: RouteAlignmentDiagnostics) {
        #expect(d.alignedDistanceMeters.isFinite)
        #expect(d.medianSpatialSeparationMeters.isFinite)
        #expect(d.p90SpatialSeparationMeters.isFinite)
        #expect(d.primaryCoverageFraction.isFinite)
        #expect(d.comparisonCoverageFraction.isFinite)
        #expect(d.primaryCoverageFraction >= 0)
        #expect(d.primaryCoverageFraction <= 1)
    }

    /// Fixed timestamp origin so every fixture is reproducible run to run.
    /// Route geometry never depends on it; alignment cost is geometry-only.
    private static let fixtureEpoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeLinearWorkout(
        distanceMeters: Double,
        stepMeters: Double,
        startOffsetMeters: Double = 0,
        lat: Double = 37.7749,
        lon: Double = -122.4194
    ) -> RunWorkout {
        let start = Self.fixtureEpoch
        var points: [RoutePoint] = []
        var d = 0.0
        while d <= distanceMeters {
            let along = d + startOffsetMeters
            let latitude = lat + (along / 111_000)
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(d / 3),
                latitude: latitude,
                longitude: lon,
                distanceFromStartMeters: d,
                elapsedSeconds: d / 3,
                paceSecondsPerKilometer: 300,
                routeSegmentIndex: 0
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + stepMeters)
        }
        return RunWorkout(routePoints: points)
    }

    private func makeNoisyWorkout(from workout: RunWorkout, noiseMeters: Double) -> RunWorkout {
        let points = workout.routePoints.enumerated().map { index, point in
            let sign = index % 2 == 0 ? 1.0 : -1.0
            let latNoise = (noiseMeters * sign) / 111_000
            return RoutePoint(
                timestamp: point.timestamp,
                latitude: point.latitude + latNoise,
                longitude: point.longitude,
                altitudeMeters: point.altitudeMeters,
                distanceFromStartMeters: point.distanceFromStartMeters,
                elapsedSeconds: point.elapsedSeconds,
                paceSecondsPerKilometer: point.paceSecondsPerKilometer,
                routeSegmentIndex: point.routeSegmentIndex
            )
        }
        return RunWorkout(routePoints: points)
    }

    private func reverseWorkout(_ workout: RunWorkout) -> RunWorkout {
        let total = workout.routePoints.last?.distanceFromStartMeters ?? 0
        let totalElapsed = workout.routePoints.last?.elapsedSeconds ?? 0
        let reversed = workout.routePoints.reversed().enumerated().map { index, point in
            RoutePoint(
                timestamp: workout.routePoints[0].timestamp.addingTimeInterval(Double(index)),
                latitude: point.latitude,
                longitude: point.longitude,
                distanceFromStartMeters: total - point.distanceFromStartMeters,
                elapsedSeconds: totalElapsed - point.elapsedSeconds,
                paceSecondsPerKilometer: point.paceSecondsPerKilometer,
                routeSegmentIndex: 0
            )
        }
        // Re-sort by increasing distance after reverse mapping.
        let ordered = reversed.sorted { $0.distanceFromStartMeters < $1.distanceFromStartMeters }
        return RunWorkout(routePoints: ordered)
    }

    private func makeGappedWorkout(
        segmentDistances: [Double],
        stepMeters: Double = 20,
        gapMeters: Double = 50
    ) -> RunWorkout {
        let start = Self.fixtureEpoch
        var points: [RoutePoint] = []
        var distance = 0.0
        var elapsed = 0.0
        for (segment, length) in segmentDistances.enumerated() {
            var local = 0.0
            while local <= length {
                let lat = 37.7749 + (distance / 111_000)
                points.append(RoutePoint(
                    timestamp: start.addingTimeInterval(elapsed),
                    latitude: lat,
                    longitude: -122.4194,
                    distanceFromStartMeters: distance,
                    elapsedSeconds: elapsed,
                    paceSecondsPerKilometer: 300,
                    routeSegmentIndex: segment
                ))
                if local >= length { break }
                local += stepMeters
                distance += stepMeters
                elapsed += stepMeters / 3
            }
            // Gap in time/distance bookkeeping: jump distance slightly without geometry bridge.
            distance += gapMeters
            elapsed += 30
        }
        return RunWorkout(routePoints: points)
    }

    /// Straight line displaced sideways by a fixed number of metres, so the two
    /// routes stay inside the supported projected extent while being far apart.
    private func makeParallelWorkout(
        distanceMeters: Double,
        stepMeters: Double,
        lateralOffsetMeters: Double,
        lat: Double = 37.7749,
        lon: Double = -122.4194
    ) -> RunWorkout {
        let metersPerDegreeLongitude = 111_000 * cos(lat * .pi / 180)
        return makeLinearWorkout(
            distanceMeters: distanceMeters,
            stepMeters: stepMeters,
            lat: lat,
            lon: lon + lateralOffsetMeters / metersPerDegreeLongitude
        )
    }

    /// Closed square loop, optionally started part-way around the perimeter.
    /// Rotated starts are what make the direction probe report `.ambiguous`.
    private func makeSquareLoopWorkout(
        sideMeters: Double,
        stepMeters: Double,
        startFraction: Double,
        lat: Double = 37.7749,
        lon: Double = -122.4194
    ) -> RunWorkout {
        let perimeter = sideMeters * 4
        let metersPerDegreeLatitude = 111_000.0
        let metersPerDegreeLongitude = 111_000 * cos(lat * .pi / 180)
        var points: [RoutePoint] = []
        var travelled = 0.0
        while travelled <= perimeter {
            let position = (travelled + startFraction * perimeter)
                .truncatingRemainder(dividingBy: perimeter)
            let east: Double
            let north: Double
            switch position {
            case ..<sideMeters:
                east = position
                north = 0
            case ..<(2 * sideMeters):
                east = sideMeters
                north = position - sideMeters
            case ..<(3 * sideMeters):
                east = sideMeters - (position - 2 * sideMeters)
                north = sideMeters
            default:
                east = 0
                north = sideMeters - (position - 3 * sideMeters)
            }
            points.append(RoutePoint(
                timestamp: Self.fixtureEpoch.addingTimeInterval(travelled / 3),
                latitude: lat + north / metersPerDegreeLatitude,
                longitude: lon + east / metersPerDegreeLongitude,
                distanceFromStartMeters: travelled,
                elapsedSeconds: travelled / 3,
                paceSecondsPerKilometer: 300,
                routeSegmentIndex: 0
            ))
            if travelled >= perimeter { break }
            travelled = min(perimeter, travelled + stepMeters)
        }
        return RunWorkout(routePoints: points)
    }

    /// Seeded GameplayKit jitter in both axes. Deterministic for a given seed;
    /// no system randomness and no wall-clock input.
    private func makeSeededNoisyWorkout(
        from workout: RunWorkout,
        noiseMeters: Double,
        seed: UInt64
    ) -> RunWorkout {
        let generator = GKMersenneTwisterRandomSource(seed: seed)
        return configuredNoisyWorkout(from: workout, noiseMeters: noiseMeters) { _ in
            (Double(generator.nextUniform()) * 2 - 1) * noiseMeters
        }
    }

    /// Exact pinned noise for `testSnapshotForGPSNoise`: its expected anchors and
    /// aligned distance were recorded from the retired generator, so those draws
    /// live as literal data in `DynamicTimeWarpingPinnedNoise`.
    private func makePinnedNoisyWorkout(
        from workout: RunWorkout,
        noiseMeters: Double,
        seed: UInt64
    ) -> RunWorkout {
        guard let units = DynamicTimeWarpingPinnedNoise.unitsBySeed[seed] else {
            preconditionFailure("missing pinned DW noise fixture for seed \(seed)")
        }
        var index = 0
        return configuredNoisyWorkout(from: workout, noiseMeters: noiseMeters) { _ in
            let unit = Double(bitPattern: units[index])
            index += 1
            return (unit * 2 - 1) * noiseMeters
        }
    }

    private func configuredNoisyWorkout(
        from workout: RunWorkout,
        noiseMeters: Double,
        symmetric: (Double) -> Double
    ) -> RunWorkout {
        let points = workout.routePoints.map { point in
            let latitudeNoise = symmetric(noiseMeters) / 111_000
            let metersPerDegreeLongitude = 111_000 * cos(point.latitude * .pi / 180)
            let longitudeNoise = symmetric(noiseMeters) / metersPerDegreeLongitude
            return RoutePoint(
                timestamp: point.timestamp,
                latitude: point.latitude + latitudeNoise,
                longitude: point.longitude + longitudeNoise,
                altitudeMeters: point.altitudeMeters,
                distanceFromStartMeters: point.distanceFromStartMeters,
                elapsedSeconds: point.elapsedSeconds,
                paceSecondsPerKilometer: point.paceSecondsPerKilometer,
                routeSegmentIndex: point.routeSegmentIndex
            )
        }
        return RunWorkout(routePoints: points)
    }
}

/// Counts cancellation observations and flips the token permanently once the
/// configured number of observations has been made.
private final class CancellationProbe: Sendable {
    private let cancelAfter: Int
    private let observations = Mutex(0)

    init(cancelAfter: Int) {
        self.cancelAfter = cancelAfter
    }

    func observe() -> Bool {
        observations.withLock { observations in
            let cancelled = observations >= cancelAfter
            observations += 1
            return cancelled
        }
    }

    var observationCount: Int {
        observations.withLock { $0 }
    }
}
