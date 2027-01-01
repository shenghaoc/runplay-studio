import Foundation

/// Constrained dynamic time warping over route geometry only.
///
/// This type builds the compact alignment samples, detects route direction, and
/// turns the matched index path into blocks, diagnostics, and quality. The
/// band-packed dynamic-programming solve itself runs in the `RouteAlignmentDtw`
/// kernel: one kernel call per alignment attempt, never one per row, cell, or
/// sample.
///
/// The whole routes are matched first. When that fails, or is only limited, and
/// one route is clearly longer, the whole shorter route is matched to a part of the longer one. A
/// pair that stays refused is solved again with one route reversed, so that the
/// reason can say whether the direction is the cause.
///
/// Complexity: O(samples × bandWidth) time and memory for the whole-route match
/// and O(shorter × longer samples) for a part. `maximumBandCells` limits both.
///
/// Alignment cost uses horizontal separation, optional heading disagreement,
/// normalized progress difference, and non-diagonal transition penalties.
/// Elapsed time, pace, HR, elevation, and cadence are never cost inputs.
public struct ConstrainedDynamicTimeWarpingAligner: RouteComparisonAligning, Sendable {
    private let sampleBuilder: RouteAlignmentSampleBuilder

    public init(sampleBuilder: RouteAlignmentSampleBuilder = RouteAlignmentSampleBuilder()) {
        self.sampleBuilder = sampleBuilder
    }

    public func align(
        primary: RunWorkout,
        comparison: RunWorkout,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        policy: RouteAlignmentPolicy = .default,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> RouteAlignmentSnapshot {
        // The DTW cost is geometry-only, so the contexts are unused.
        _ = primaryContext
        _ = comparisonContext

        let samplePair: RouteAlignmentSamplePair
        switch buildSamplePair(
            primary: primary, comparison: comparison, policy: policy, isCancelled: isCancelled
        ) {
        case .success(let pair):
            samplePair = pair
        case .failure(let error):
            return unavailableSnapshot(for: error as? RouteAlignmentSampleError, policy: policy)
        }

        if isCancelled() {
            return .unavailable(reason: .cancelled)
        }

        let direction = detectDirection(
            primary: samplePair.primary,
            comparison: samplePair.comparison,
            policy: policy,
            isCancelled: isCancelled
        )
        if isCancelled() {
            return .unavailable(reason: .cancelled)
        }

        do {
            return try match(
                samples: samplePair,
                direction: direction,
                policy: policy,
                isCancelled: isCancelled
            )
        } catch is RouteAlignmentCancellation {
            return .unavailable(reason: .cancelled)
        } catch {
            return .unavailable(
                reason: .algorithmFailure,
                diagnostics: RouteAlignmentDiagnostics(
                    primaryRouteDistanceMeters: samplePair.primaryRouteDistanceMeters,
                    comparisonRouteDistanceMeters: samplePair.comparisonRouteDistanceMeters,
                    primarySampleCount: samplePair.primary.count,
                    comparisonSampleCount: samplePair.comparison.count,
                    effectiveSampleIntervalMeters: samplePair.effectiveSampleIntervalMeters,
                    detectedDirection: direction,
                    warnings: [coreLocalized("Alignment algorithm failed.")]
                )
            )
        }
    }

    private func buildSamplePair(
        primary: RunWorkout,
        comparison: RunWorkout,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) -> Result<RouteAlignmentSamplePair, Error> {
        do {
            return .success(try sampleBuilder.build(
                primary: primary,
                comparison: comparison,
                policy: policy,
                isCancelled: isCancelled
            ))
        } catch {
            return .failure(error)
        }
    }

    /// The unavailable snapshot for a sample-building failure: each sample
    /// error has its reason, and any other error is an algorithm failure.
    private func unavailableSnapshot(
        for error: RouteAlignmentSampleError?, policy: RouteAlignmentPolicy
    ) -> RouteAlignmentSnapshot {
        switch error {
        case .cancelled:
            return .unavailable(reason: .cancelled)
        case .insufficientRouteData:
            return .unavailable(reason: .insufficientRouteData)
        case .unsupportedGeographicExtent:
            return .unavailable(reason: .unsupportedGeographicExtent)
        case .resourceLimit:
            return .unavailable(reason: .resourceLimit)
        case .none:
            return .unavailable(reason: .algorithmFailure)
        }
    }

    // MARK: - Direction probe

    /// Internal so route grouping can reuse the same coarse ordered-sequence
    /// probe; it makes no kernel call.
    func detectDirection(
        primary: [RouteAlignmentSample],
        comparison: [RouteAlignmentSample],
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) -> RouteAlignmentDirection {
        let probeCount = max(4, policy.directionProbeSampleCount)
        let primaryProbe = coarseSamples(primary, count: probeCount)
        let comparisonProbe = coarseSamples(comparison, count: probeCount)
        guard primaryProbe.count >= 4, comparisonProbe.count >= 4 else { return .unknown }
        if isCancelled() { return .unknown }

        // Ordered sequential cost (not bag-of-points nearest neighbour) so a
        // reversed straight route is distinguishable from the forward sequence.
        let forward = orderedSequenceCost(primaryProbe, comparisonProbe)
        let reversed = orderedSequenceCost(primaryProbe, Array(comparisonProbe.reversed()))
        guard forward.isFinite, reversed.isFinite else { return .unknown }

        // Heading agreement on long edges as a secondary signal.
        let headingAgreement = meanHeadingAgreement(Array(zip(primaryProbe, comparisonProbe)))

        if reversed + 1e-6 < forward * policy.oppositeDirectionCostRatio {
            return .opposite
        }
        if headingAgreement < -0.25, reversed <= forward {
            return .opposite
        }
        if forward + 1e-6 < reversed * policy.oppositeDirectionCostRatio {
            return .same
        }
        if headingAgreement > 0.35, forward <= reversed {
            return .same
        }
        return .ambiguous
    }

    private func coarseSamples(_ samples: [RouteAlignmentSample], count: Int) -> [RouteAlignmentSample] {
        guard samples.count > count else { return samples }
        var result: [RouteAlignmentSample] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let sourceIndex = Int(Double(index) * Double(samples.count - 1) / Double(count - 1))
            result.append(samples[sourceIndex])
        }
        return result
    }

    /// Mean Euclidean distance between co-indexed coarse samples.
    private func orderedSequenceCost(
        _ primary: [RouteAlignmentSample],
        _ comparison: [RouteAlignmentSample]
    ) -> Double {
        let count = min(primary.count, comparison.count)
        guard count > 0 else { return .infinity }
        var total = 0.0
        for index in 0..<count {
            let dx = primary[index].xMeters - comparison[index].xMeters
            let dz = primary[index].zMeters - comparison[index].zMeters
            total += (dx * dx + dz * dz).squareRoot()
        }
        return total / Double(count)
    }

    /// Mean cosine of heading difference in [-1, 1]; positive means same-ish.
    private func meanHeadingAgreement(
        _ pairs: [(primary: RouteAlignmentSample, comparison: RouteAlignmentSample)]
    ) -> Double {
        var sum = 0.0
        var used = 0
        for pair in pairs {
            guard let h1 = pair.primary.headingRadians, let h2 = pair.comparison.headingRadians else { continue }
            var delta = abs(h1 - h2)
            if delta > .pi { delta = 2 * .pi - delta }
            sum += cos(delta)
            used += 1
        }
        guard used > 0 else { return 0 }
        return sum / Double(used)
    }

    // MARK: - DTW

    /// Which part of the two routes an attempt matches.
    private enum MatchScope {
        case whole
        case part(longerIsPrimary: Bool)
    }

    /// Matches the routes, and gives a refused pair its real reason. The probe's
    /// `direction` never refuses a pair: on an out-and-back route both orders
    /// cost about the same, so GPS noise can decide it.
    private func match(
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot {
        let forward = try attempt(
            samples: samples, direction: direction == .opposite ? .unknown : direction,
            policy: policy, isCancelled: isCancelled
        )
        let forwardMedian = median(of: forward)
        if forward.availability.isAvailable, forwardMedian <= policy.excellentMedianSeparationMeters {
            return forward
        }

        // The two sides of a narrow loop are close enough to pass the
        // separation limits in the wrong direction, so a clearly better fit
        // against the reversed route decides.
        let reversedSamples = samples.reversingComparison()
        let reversed = try attempt(
            samples: reversedSamples, direction: .unknown, policy: policy, isCancelled: isCancelled
        )
        if reversed.availability.isAvailable,
           median(of: reversed) + policy.excellentMedianSeparationMeters < forwardMedian {
            return oppositeDirectionSnapshot(samples: samples)
        }
        if forward.availability.isAvailable { return forward }

        if try isSameLoopFromAnotherStart(samples, policy: policy, isCancelled: isCancelled) {
            return .unavailable(reason: .ambiguousGeometry, diagnostics: forward.diagnostics)
        }
        if try isSameLoopFromAnotherStart(reversedSamples, policy: policy, isCancelled: isCancelled) {
            return oppositeDirectionSnapshot(samples: samples)
        }
        return forward
    }

    /// The median separation of a match, or infinity when there is none.
    private func median(of snapshot: RouteAlignmentSnapshot) -> Double {
        snapshot.diagnostics.alignedDistanceMeters > 0
            ? snapshot.diagnostics.medianSpatialSeparationMeters : .infinity
    }

    private func oppositeDirectionSnapshot(samples: RouteAlignmentSamplePair) -> RouteAlignmentSnapshot {
        var diagnostics = diagnostics(samples: samples, direction: .opposite)
        diagnostics.warnings = [
            coreLocalized("Opposite direction detected; cumulative-time alignment is unavailable.")
        ]
        return .unavailable(reason: .oppositeDirection, diagnostics: diagnostics)
    }

    /// The whole-route match, then the shorter route against a part of the
    /// longer one when the longer route is longer than an unmatched end may be.
    /// A limited whole match is not enough there: it can hide a lap in warp
    /// steps, so a better part replaces it.
    private func attempt(
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot {
        let whole = try solve(
            .whole, samples: samples, direction: direction, policy: policy, isCancelled: isCancelled
        )
        let longer = max(samples.primaryRouteDistanceMeters, samples.comparisonRouteDistanceMeters)
        let shorter = min(samples.primaryRouteDistanceMeters, samples.comparisonRouteDistanceMeters)
        let wholeQuality = whole.availability.quality
        guard wholeQuality == nil || wholeQuality == .limited,
              longer - shorter > policy.maximumUnmatchedDistance(forRouteDistance: longer)
        else { return whole }
        let part = try solve(
            .part(longerIsPrimary: samples.primaryRouteDistanceMeters > samples.comparisonRouteDistanceMeters),
            samples: samples, direction: .unknown, policy: policy, isCancelled: isCancelled
        )
        let partIsBetter = part.availability.isAvailable && part.availability.quality != .limited
        return wholeQuality == nil || partIsBetter ? part : whole
    }

    /// Whether both routes are loops and one fits the other when it starts at
    /// another point: the shorter loop then fits a part of two laps of the
    /// longer one.
    private func isSameLoopFromAnotherStart(
        _ samples: RouteAlignmentSamplePair,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> Bool {
        let isLoop = { (route: [RouteAlignmentSample]) in
            guard let first = route.first, let last = route.last else { return false }
            return hypot(first.xMeters - last.xMeters, first.zMeters - last.zMeters)
                <= policy.maximumAcceptedP90SeparationMeters
        }
        guard isLoop(samples.primary), isLoop(samples.comparison) else { return false }
        let primaryIsLonger = samples.primaryRouteDistanceMeters >= samples.comparisonRouteDistanceMeters
        return try solve(
            .part(longerIsPrimary: primaryIsLonger), samples: samples.repeatingRoute(primary: primaryIsLonger),
            direction: .unknown, policy: policy, isCancelled: isCancelled
        ).availability.isAvailable
    }

    /// One kernel call, then the first of its paths that is accepted. When none
    /// is, the first path gives the reason.
    private func solve(
        _ scope: MatchScope,
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot {
        let refused = { (reason: RouteAlignmentUnavailableReason) in
            RouteAlignmentSnapshot.unavailable(
                reason: reason, diagnostics: diagnostics(samples: samples, direction: direction)
            )
        }
        guard samples.primary.count >= policy.minimumSamplesPerRoute,
              samples.comparison.count >= policy.minimumSamplesPerRoute
        else { return refused(.insufficientRouteData) }

        // Band packing, the dynamic-programming sweep, endpoint selection, and
        // path reconstruction happen in one bounded kernel call. There is no
        // kernel call per row, cell, or sample.
        let paths: [[RouteAlignmentDtwCell]]
        do {
            paths = try solvedPaths(scope, samples: samples, policy: policy, isCancelled: isCancelled)
        } catch is CancellationError {
            throw RouteAlignmentCancellation()
        } catch RouteAlignmentDtwError.resourceLimit {
            return refused(.resourceLimit)
        } catch RouteAlignmentDtwError.noPath {
            return refused(.routesTooFarApart)
        }

        var firstRefusal: RouteAlignmentSnapshot?
        for path in paths {
            let snapshot = snapshot(of: path, scope: scope, samples: samples, direction: direction, policy: policy)
            if snapshot.availability.isAvailable { return snapshot }
            firstRefusal = firstRefusal ?? snapshot
        }
        return firstRefusal ?? refused(.routesTooFarApart)
    }

    /// The blocks of one path, and their classification.
    private func snapshot(
        of path: [RouteAlignmentDtwCell],
        scope: MatchScope,
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection,
        policy: RouteAlignmentPolicy
    ) -> RouteAlignmentSnapshot {
        // Build anchors and blocks; split when either sample crosses a segment gap.
        let built = buildBlocks(
            path: path, primary: samples.primary, comparison: samples.comparison, policy: policy
        )
        var diagnostics = makeDiagnostics(
            scope: scope, samples: samples, direction: direction, path: path, built: built
        )
        let availability = classify(diagnostics: diagnostics, scope: scope, policy: policy)
        if case .unavailable(let reason) = availability {
            return .unavailable(reason: reason, diagnostics: diagnostics)
        }
        // The direction of the matched part itself, whatever the probe said.
        let matchedPairs = path.map { (primary: samples.primary[$0.primaryIndex], comparison: samples.comparison[$0.comparisonIndex]) }
        if meanHeadingAgreement(matchedPairs) < 0 {
            return oppositeDirectionSnapshot(samples: samples)
        }
        if direction == .ambiguous {
            diagnostics.warnings.append(
                coreLocalized("Route geometry is somewhat ambiguous; treat local deltas cautiously.")
            )
        } else {
            diagnostics.detectedDirection = .same
        }
        return RouteAlignmentSnapshot(blocks: built.blocks, diagnostics: diagnostics, availability: availability)
    }

    /// The matched path in primary and comparison indices, or each part that
    /// fits about equally well, in route order. The open start of a
    /// whole-route path moves along one route only. Those steps are an
    /// unmatched start, not a warp, so the path begins after them.
    private func solvedPaths(
        _ scope: MatchScope,
        samples: RouteAlignmentSamplePair,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> [[RouteAlignmentDtwCell]] {
        switch scope {
        case .whole:
            let cells = try RouteAlignmentDtw.solve(
                primary: samples.primary,
                comparison: samples.comparison,
                primaryRouteDistanceMeters: samples.primaryRouteDistanceMeters,
                comparisonRouteDistanceMeters: samples.comparisonRouteDistanceMeters,
                effectiveSampleIntervalMeters: samples.effectiveSampleIntervalMeters,
                policy: policy,
                isCancelled: isCancelled
            ).cells
            guard cells.count > 1, cells[1].step != .diagonal else { return [cells] }
            let openStart = cells.dropFirst().prefix { $0.step == cells[1].step }
            let start = openStart[openStart.endIndex - 1]
            return [[RouteAlignmentDtwCell(
                primaryIndex: start.primaryIndex, comparisonIndex: start.comparisonIndex, step: .diagonal
            )] + cells[openStart.endIndex...]]
        case .part(let longerIsPrimary):
            let parts = try RouteAlignmentDtw.solvePart(
                shorter: longerIsPrimary ? samples.comparison : samples.primary,
                longer: longerIsPrimary ? samples.primary : samples.comparison,
                policy: policy,
                isCancelled: isCancelled
            )
            return longerIsPrimary ? parts.map { $0.map(\.swappingRoutes) } : parts
        }
    }

    // MARK: - Blocks

    private struct BuiltBlocks {
        let blocks: [RouteAlignmentBlock]
        let primaryMatchedDistance: Double
        let comparisonMatchedDistance: Double
    }

    private func buildBlocks(
        path: [RouteAlignmentDtwCell],
        primary: [RouteAlignmentSample],
        comparison: [RouteAlignmentSample],
        policy: RouteAlignmentPolicy
    ) -> BuiltBlocks {
        guard !path.isEmpty else {
            return BuiltBlocks(blocks: [], primaryMatchedDistance: 0, comparisonMatchedDistance: 0)
        }

        var blocks: [RouteAlignmentBlock] = []
        var currentAnchors: [RouteAlignmentAnchor] = []
        var alignedProgress = 0.0
        var lastPrimaryDistance = primary[path[0].primaryIndex].distanceFromStartMeters
        var lastComparisonDistance = comparison[path[0].comparisonIndex].distanceFromStartMeters
        var lastPrimarySegment = primary[path[0].primaryIndex].routeSegmentIndex
        var lastComparisonSegment = comparison[path[0].comparisonIndex].routeSegmentIndex
        var primaryMatched = 0.0
        var comparisonMatched = 0.0

        func flushBlock() {
            guard currentAnchors.count >= 2 else {
                currentAnchors.removeAll(keepingCapacity: true)
                return
            }
            blocks.append(RouteAlignmentBlock(id: blocks.count, anchors: currentAnchors))
            currentAnchors.removeAll(keepingCapacity: true)
        }

        for (index, cell) in path.enumerated() {
            let pSample = primary[cell.primaryIndex]
            let cSample = comparison[cell.comparisonIndex]
            let segmentBreak = pSample.routeSegmentIndex != lastPrimarySegment
                || cSample.routeSegmentIndex != lastComparisonSegment

            if segmentBreak && !currentAnchors.isEmpty {
                flushBlock()
                // Restart aligned progress continuity but keep cumulative domain increasing.
                // Aligned progress continues across blocks without filling the gap.
                lastPrimaryDistance = pSample.distanceFromStartMeters
                lastComparisonDistance = cSample.distanceFromStartMeters
            }

            let primaryDelta = max(0, pSample.distanceFromStartMeters - lastPrimaryDistance)
            let comparisonDelta = max(0, cSample.distanceFromStartMeters - lastComparisonDistance)
            let advance = alignedAdvance(cell.step, primaryDelta: primaryDelta, comparisonDelta: comparisonDelta)
            if index > 0, advance > 0 {
                alignedProgress += advance
            }

            let separation = hypot(pSample.xMeters - cSample.xMeters, pSample.zMeters - cSample.zMeters)
            // Avoid duplicate anchors with identical aligned progress and distances.
            if let last = currentAnchors.last,
               abs(last.primaryDistanceMeters - pSample.distanceFromStartMeters) < 1e-6,
               abs(last.comparisonDistanceMeters - cSample.distanceFromStartMeters) < 1e-6 {
                lastPrimaryDistance = pSample.distanceFromStartMeters
                lastComparisonDistance = cSample.distanceFromStartMeters
                lastPrimarySegment = pSample.routeSegmentIndex
                lastComparisonSegment = cSample.routeSegmentIndex
                continue
            }

            placeAnchor(
                primary: pSample, comparison: cSample, separation: separation,
                alignedProgress: &alignedProgress, currentAnchors: &currentAnchors, blocks: blocks
            )

            if primaryDelta > 0 { primaryMatched += primaryDelta }
            if comparisonDelta > 0 { comparisonMatched += comparisonDelta }
            lastPrimaryDistance = pSample.distanceFromStartMeters
            lastComparisonDistance = cSample.distanceFromStartMeters
            lastPrimarySegment = pSample.routeSegmentIndex
            lastComparisonSegment = cSample.routeSegmentIndex
        }
        flushBlock()

        let normalized = normalizedBlocks(blocks)

        return BuiltBlocks(
            blocks: normalized,
            primaryMatchedDistance: primaryMatched,
            comparisonMatchedDistance: comparisonMatched
        )
    }

    /// Aligned progress advances by the larger matched travel when both move,
    /// or by the moving side alone on warp steps.
    private func alignedAdvance(
        _ step: RouteAlignmentDtwStep, primaryDelta: Double, comparisonDelta: Double
    ) -> Double {
        switch step {
        case .diagonal:
            return max(primaryDelta, comparisonDelta)
        case .primaryOnly:
            return primaryDelta
        case .comparisonOnly:
            return comparisonDelta
        }
    }

    /// Adds one path cell's anchor to the open block. If aligned progress did
    /// not move and the block already has an anchor, the later pair replaces
    /// the last anchor only when neither distance went back. A block's first
    /// anchor starts at zero, or at the previous block's end after a gap.
    private func placeAnchor(
        primary pSample: RouteAlignmentSample,
        comparison cSample: RouteAlignmentSample,
        separation: Double,
        alignedProgress: inout Double,
        currentAnchors: inout [RouteAlignmentAnchor],
        blocks: [RouteAlignmentBlock]
    ) {
        if let last = currentAnchors.last, abs(last.alignedProgressMeters - alignedProgress) < 1e-9 {
            if pSample.distanceFromStartMeters >= last.primaryDistanceMeters
                && cSample.distanceFromStartMeters >= last.comparisonDistanceMeters {
                currentAnchors[currentAnchors.count - 1] = RouteAlignmentAnchor(
                    alignedProgressMeters: alignedProgress,
                    primaryDistanceMeters: pSample.distanceFromStartMeters,
                    comparisonDistanceMeters: cSample.distanceFromStartMeters,
                    spatialSeparationMeters: separation
                )
            }
        } else {
            if currentAnchors.isEmpty && blocks.isEmpty {
                alignedProgress = 0
            } else if currentAnchors.isEmpty && !blocks.isEmpty {
                // Continue after gap without inserting gap distance.
                alignedProgress = blocks[blocks.count - 1].alignedEndMeters
            }
            currentAnchors.append(
                RouteAlignmentAnchor(
                    alignedProgressMeters: alignedProgress,
                    primaryDistanceMeters: pSample.distanceFromStartMeters,
                    comparisonDistanceMeters: cSample.distanceFromStartMeters,
                    spatialSeparationMeters: separation
                )
            )
        }
    }

    /// Re-normalize aligned progress to be continuous 0...total across
    /// blocks, keeping only blocks with at least two monotonic anchors.
    private func normalizedBlocks(_ blocks: [RouteAlignmentBlock]) -> [RouteAlignmentBlock] {
        var normalized: [RouteAlignmentBlock] = []
        var cursor = 0.0
        for block in blocks {
            guard let first = block.anchors.first, let last = block.anchors.last else { continue }
            let span = max(0, last.alignedProgressMeters - first.alignedProgressMeters)
            var newAnchors: [RouteAlignmentAnchor] = []
            newAnchors.reserveCapacity(block.anchors.count)
            for anchor in block.anchors {
                let local = anchor.alignedProgressMeters - first.alignedProgressMeters
                newAnchors.append(
                    RouteAlignmentAnchor(
                        alignedProgressMeters: cursor + local,
                        primaryDistanceMeters: anchor.primaryDistanceMeters,
                        comparisonDistanceMeters: anchor.comparisonDistanceMeters,
                        spatialSeparationMeters: anchor.spatialSeparationMeters
                    )
                )
            }
            // Keep distances non-decreasing inside the block.
            newAnchors = enforceMonotonic(newAnchors)
            guard newAnchors.count >= 2 else { continue }
            normalized.append(RouteAlignmentBlock(id: normalized.count, anchors: newAnchors))
            cursor += span
        }
        return normalized
    }

    private func enforceMonotonic(_ anchors: [RouteAlignmentAnchor]) -> [RouteAlignmentAnchor] {
        guard !anchors.isEmpty else { return anchors }
        var result: [RouteAlignmentAnchor] = []
        result.reserveCapacity(anchors.count)
        var lastP = -Double.infinity
        var lastC = -Double.infinity
        var lastA = -Double.infinity
        for anchor in anchors {
            let p = max(anchor.primaryDistanceMeters, lastP)
            let c = max(anchor.comparisonDistanceMeters, lastC)
            let a = max(anchor.alignedProgressMeters, lastA)
            result.append(
                RouteAlignmentAnchor(
                    alignedProgressMeters: a,
                    primaryDistanceMeters: p,
                    comparisonDistanceMeters: c,
                    spatialSeparationMeters: anchor.spatialSeparationMeters
                )
            )
            lastP = p
            lastC = c
            lastA = a
        }
        return result
    }

    // MARK: - Quality

    /// Coverage and unmatched ends count for both routes of a whole match, and
    /// for the shorter route alone when it is matched to a part.
    private func classify(
        diagnostics: RouteAlignmentDiagnostics,
        scope: MatchScope,
        policy: RouteAlignmentPolicy
    ) -> RouteAlignmentAvailability {
        let primary = RouteEnds(
            coverage: diagnostics.primaryCoverageFraction,
            longestUnmatchedEndMeters: max(
                diagnostics.primaryUnmatchedPrefixMeters, diagnostics.primaryUnmatchedSuffixMeters
            ),
            routeDistanceMeters: diagnostics.primaryRouteDistanceMeters
        )
        let comparison = RouteEnds(
            coverage: diagnostics.comparisonCoverageFraction,
            longestUnmatchedEndMeters: max(
                diagnostics.comparisonUnmatchedPrefixMeters, diagnostics.comparisonUnmatchedSuffixMeters
            ),
            routeDistanceMeters: diagnostics.comparisonRouteDistanceMeters
        )
        let judged = switch scope {
        case .whole: [primary, comparison]
        case .part(let longerIsPrimary): [longerIsPrimary ? comparison : primary]
        }
        let coverage = judged.map(\.coverage).min() ?? 0

        if diagnostics.alignedDistanceMeters < policy.minimumAlignedDistanceMeters {
            return .unavailable(.insufficientMatchedDistance)
        }
        if coverage < policy.minimumCoverageFraction {
            return .unavailable(.insufficientCoverage)
        }
        if diagnostics.medianSpatialSeparationMeters > policy.acceptableMedianSeparationMeters
            || diagnostics.p90SpatialSeparationMeters > policy.maximumAcceptedP90SeparationMeters {
            return .unavailable(.routesTooFarApart)
        }

        // The kernel itself keeps each warp run within the policy's limit.
        let warpSteps = diagnostics.primaryOnlyWarpStepCount + diagnostics.comparisonOnlyWarpStepCount
        let warpFraction = Double(warpSteps) / Double(max(1, diagnostics.diagonalStepCount + warpSteps))
        if warpFraction > policy.maximumAcceptedWarpFraction {
            return .unavailable(.excessiveWarping)
        }

        // One sample interval of quantisation slack.
        let slack = max(diagnostics.effectiveSampleIntervalMeters, 1)
        let endsAreWithinLimit = judged.allSatisfy {
            $0.longestUnmatchedEndMeters
                <= policy.maximumUnmatchedDistance(forRouteDistance: $0.routeDistanceMeters) + slack
        }
        guard endsAreWithinLimit else { return .unavailable(.insufficientCoverage) }

        return .available(quality(
            diagnostics: diagnostics, coverage: coverage, warpFraction: warpFraction, policy: policy
        ))
    }

    private struct RouteEnds {
        let coverage: Double
        let longestUnmatchedEndMeters: Double
        let routeDistanceMeters: Double
    }

    /// The quality tier of an alignment that passed every availability
    /// check: excellent or good when coverage, separation and warping all meet
    /// that tier, limited otherwise.
    private func quality(
        diagnostics: RouteAlignmentDiagnostics, coverage: Double, warpFraction: Double, policy: RouteAlignmentPolicy
    ) -> RouteAlignmentQuality {
        if coverage >= policy.excellentCoverageFraction
            && diagnostics.medianSpatialSeparationMeters <= policy.excellentMedianSeparationMeters
            && diagnostics.p90SpatialSeparationMeters <= policy.excellentP90SeparationMeters
            && warpFraction <= policy.excellentMaximumWarpFraction {
            return .excellent
        }
        if coverage >= policy.goodCoverageFraction
            && diagnostics.medianSpatialSeparationMeters <= policy.goodMedianSeparationMeters
            && diagnostics.p90SpatialSeparationMeters <= policy.goodP90SeparationMeters
            && warpFraction <= policy.goodMaximumWarpFraction {
            return .good
        }
        return .limited
    }

    // MARK: - Diagnostics helpers

    private func diagnostics(
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection
    ) -> RouteAlignmentDiagnostics {
        RouteAlignmentDiagnostics(
            primaryRouteDistanceMeters: samples.primaryRouteDistanceMeters,
            comparisonRouteDistanceMeters: samples.comparisonRouteDistanceMeters,
            primarySampleCount: samples.primary.count,
            comparisonSampleCount: samples.comparison.count,
            effectiveSampleIntervalMeters: samples.effectiveSampleIntervalMeters,
            detectedDirection: direction
        )
    }

    private func makeDiagnostics(
        scope: MatchScope,
        samples: RouteAlignmentSamplePair,
        direction: RouteAlignmentDirection,
        path: [RouteAlignmentDtwCell],
        built: BuiltBlocks
    ) -> RouteAlignmentDiagnostics {
        let blocks = built.blocks
        let matchedRange = { (route: [RouteAlignmentSample], index: KeyPath<RouteAlignmentDtwCell, Int>) in
            guard let first = path.first, let last = path.last else { return 0.0...0.0 }
            let start = route[first[keyPath: index]].distanceFromStartMeters
            return start...max(start, route[last[keyPath: index]].distanceFromStartMeters)
        }
        let primaryRange = matchedRange(samples.primary, \.primaryIndex)
        let comparisonRange = matchedRange(samples.comparison, \.comparisonIndex)
        let longerRunMatchedRange: ClosedRange<Double>? = switch scope {
        case .whole: nil
        case .part(let longerIsPrimary): longerIsPrimary ? primaryRange : comparisonRange
        }

        var diagonal = 0
        var primaryWarp = 0
        var comparisonWarp = 0
        var maxWarpRun = 0
        var currentWarpRun = 0
        for cell in path {
            switch cell.step {
            case .diagonal:
                diagonal += 1
                currentWarpRun = 0
            case .primaryOnly:
                primaryWarp += 1
                currentWarpRun += 1
                maxWarpRun = max(maxWarpRun, currentWarpRun)
            case .comparisonOnly:
                comparisonWarp += 1
                currentWarpRun += 1
                maxWarpRun = max(maxWarpRun, currentWarpRun)
            }
        }

        var weighted: [DistanceWeightedStatistics.WeightedSample] = []
        var maxSep = 0.0
        var sumSep = 0.0
        var sepCount = 0
        for block in blocks {
            let anchors = block.anchors
            guard anchors.count >= 2 else { continue }
            for index in 1..<anchors.count {
                let prev = anchors[index - 1]
                let curr = anchors[index]
                let weight = max(0, curr.alignedProgressMeters - prev.alignedProgressMeters)
                let value = curr.spatialSeparationMeters
                if value.isFinite {
                    maxSep = max(maxSep, value)
                    sumSep += value
                    sepCount += 1
                    if weight > 0 {
                        weighted.append(.init(value: value, weight: weight))
                    }
                }
            }
        }

        let mean = sepCount > 0 ? sumSep / Double(sepCount) : 0
        let median = DistanceWeightedStatistics.weightedMedian(weighted) ?? mean
        let p90 = DistanceWeightedStatistics.weightedQuantile(weighted, quantile: 0.9) ?? maxSep
        let aligned = blocks.last?.alignedEndMeters ?? 0
        let primaryCoverage = samples.primaryRouteDistanceMeters > 0
            ? min(1, built.primaryMatchedDistance / samples.primaryRouteDistanceMeters) : 0
        let comparisonCoverage = samples.comparisonRouteDistanceMeters > 0
            ? min(1, built.comparisonMatchedDistance / samples.comparisonRouteDistanceMeters) : 0

        return RouteAlignmentDiagnostics(
            primaryRouteDistanceMeters: samples.primaryRouteDistanceMeters,
            comparisonRouteDistanceMeters: samples.comparisonRouteDistanceMeters,
            primarySampleCount: samples.primary.count,
            comparisonSampleCount: samples.comparison.count,
            effectiveSampleIntervalMeters: samples.effectiveSampleIntervalMeters,
            alignedDistanceMeters: aligned,
            primaryCoverageFraction: primaryCoverage,
            comparisonCoverageFraction: comparisonCoverage,
            medianSpatialSeparationMeters: median,
            p90SpatialSeparationMeters: p90,
            diagonalStepCount: diagonal,
            primaryOnlyWarpStepCount: primaryWarp,
            comparisonOnlyWarpStepCount: comparisonWarp,
            maximumConsecutiveWarpRun: maxWarpRun,
            primaryUnmatchedPrefixMeters: primaryRange.lowerBound,
            primaryUnmatchedSuffixMeters: max(0, samples.primaryRouteDistanceMeters - primaryRange.upperBound),
            comparisonUnmatchedPrefixMeters: comparisonRange.lowerBound,
            comparisonUnmatchedSuffixMeters: max(
                0, samples.comparisonRouteDistanceMeters - comparisonRange.upperBound
            ),
            longerRunMatchedRangeMeters: longerRunMatchedRange,
            detectedDirection: direction,
            warnings: []
        )
    }
}

extension RouteAlignmentSamplePair {
    /// The pair with the comparison travelled in the opposite direction.
    fileprivate func reversingComparison() -> RouteAlignmentSamplePair {
        replacing(
            comparison: RouteGroupingMatcher.reversedSamples(
                comparison, totalDistanceMeters: comparisonRouteDistanceMeters
            )
        )
    }

    /// The pair with two laps of one route.
    fileprivate func repeatingRoute(primary repeatsPrimary: Bool) -> RouteAlignmentSamplePair {
        let route = repeatsPrimary ? primary : comparison
        let distance = repeatsPrimary ? primaryRouteDistanceMeters : comparisonRouteDistanceMeters
        let secondLap = route.map {
            RouteAlignmentSample(
                xMeters: $0.xMeters, zMeters: $0.zMeters,
                distanceFromStartMeters: $0.distanceFromStartMeters + distance,
                routeSegmentIndex: $0.routeSegmentIndex, elapsedSeconds: nil,
                headingRadians: $0.headingRadians, normalizedProgress: $0.normalizedProgress
            )
        }
        return repeatsPrimary
            ? replacing(primary: route + secondLap, primaryDistance: distance * 2)
            : replacing(comparison: route + secondLap, comparisonDistance: distance * 2)
    }

    private func replacing(
        primary newPrimary: [RouteAlignmentSample]? = nil,
        comparison newComparison: [RouteAlignmentSample]? = nil,
        primaryDistance: Double? = nil,
        comparisonDistance: Double? = nil
    ) -> RouteAlignmentSamplePair {
        RouteAlignmentSamplePair(
            primary: newPrimary ?? primary,
            comparison: newComparison ?? comparison,
            primaryRouteDistanceMeters: primaryDistance ?? primaryRouteDistanceMeters,
            comparisonRouteDistanceMeters: comparisonDistance ?? comparisonRouteDistanceMeters,
            effectiveSampleIntervalMeters: effectiveSampleIntervalMeters,
            centerLatitude: centerLatitude,
            centerLongitude: centerLongitude
        )
    }
}

extension RouteAlignmentDtwCell {
    /// The same step with the two routes exchanged.
    fileprivate var swappingRoutes: RouteAlignmentDtwCell {
        let swappedStep: RouteAlignmentDtwStep = switch step {
        case .diagonal: .diagonal
        case .primaryOnly: .comparisonOnly
        case .comparisonOnly: .primaryOnly
        }
        return RouteAlignmentDtwCell(
            primaryIndex: comparisonIndex, comparisonIndex: primaryIndex, step: swappedStep
        )
    }
}

// MARK: - Kernel entry points

extension RouteAlignmentDtw {
    /// Solves one whole-route attempt in one kernel call.
    ///
    /// - Throws: `CancellationError`, or the kernel's `RouteAlignmentDtwError`.
    static func solve(
        primary: [RouteAlignmentSample],
        comparison: [RouteAlignmentSample],
        primaryRouteDistanceMeters: Double,
        comparisonRouteDistanceMeters: Double,
        effectiveSampleIntervalMeters: Double,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentDtwPath {
        try checkingCancellation(isCancelled) {
            try solve(
                primary: primary.span,
                comparison: comparison.span,
                primaryRouteDistanceMeters: primaryRouteDistanceMeters,
                comparisonRouteDistanceMeters: comparisonRouteDistanceMeters,
                effectiveSampleIntervalMeters: effectiveSampleIntervalMeters,
                policy: policy
            )
        }
    }

    /// Solves one attempt on a part of the longer route in one kernel call.
    ///
    /// - Throws: `CancellationError`, or the kernel's `RouteAlignmentDtwError`.
    static func solvePart(
        shorter: [RouteAlignmentSample],
        longer: [RouteAlignmentSample],
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> [[RouteAlignmentDtwCell]] {
        try checkingCancellation(isCancelled) {
            try solvePart(shorter: shorter.span, longer: longer.span, policy: policy)
        }
    }

    /// Cancellation is checked before and after a solve, never inside it, and
    /// takes precedence over every kernel outcome.
    private static func checkingCancellation<Solution>(
        _ isCancelled: @Sendable () -> Bool, solve: () throws -> Solution
    ) throws -> Solution {
        if isCancelled() { throw CancellationError() }
        let solution = Result(catching: solve)
        if isCancelled() { throw CancellationError() }
        return try solution.get()
    }
}
