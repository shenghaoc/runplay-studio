/// The status failures DTW can report with borrowed input spans and owned output.
enum RouteAlignmentDtwError: Error, Equatable {
    case invalidPolicy
    case invalidInputContract
    case resourceLimit
    case noPath
    case internalFailure
}

extension RouteAlignmentPolicy {
    /// Whether every `Double` that the solver reads is finite.
    fileprivate var hasFiniteSolverValues: Bool {
        bandWidthFraction.isFinite
            && maximumUnmatchedPrefixSuffixMeters.isFinite
            && maximumUnmatchedPrefixSuffixFraction.isFinite
            && unmatchedEndSampleCost.isFinite
            && equalPartCostPerSample.isFinite
            && nonDiagonalStepPenalty.isFinite
            && spatialDistanceCostScaleMeters.isFinite
            && maximumSpatialCost.isFinite
            && headingPenaltyWeight.isFinite
            && progressPenaltyWeight.isFinite
    }
}

enum RouteAlignmentDtwStep: UInt8, Sendable {
    case diagonal = 0
    case primaryOnly = 1
    case comparisonOnly = 2
}

struct RouteAlignmentDtwCell: Equatable, Sendable {
    let primaryIndex: Int
    let comparisonIndex: Int
    let step: RouteAlignmentDtwStep

    init(primaryIndex: Int, comparisonIndex: Int, step: RouteAlignmentDtwStep) {
        self.primaryIndex = primaryIndex
        self.comparisonIndex = comparisonIndex
        self.step = step
    }
}

struct RouteAlignmentDtwPath: Sendable {
    let cells: [RouteAlignmentDtwCell]
    let bandRadius: Int
    let bandCellCount: Int
    let bestEndCost: Double
}

/// Banded dynamic time warping between two sampled routes, with open ends.
/// `RouteAlignmentSample` keeps its coordinates and heading finite and its
/// progress in 0...1, so the solver does not check them again.
enum RouteAlignmentDtw {
    private static let unreachable = Double.greatestFiniteMagnitude / 4
    private static let unset = UInt8.max

    private struct Row {
        let start: Int
        let end: Int
        let offset: Int

        @inline(__always)
        func index(_ column: Int) -> Int {
            column >= start && column <= end ? offset + (column - start) : -1
        }
    }

    private static func saturatingInt(_ value: Double) -> Int {
        if value.isNaN { return 0 }
        // Double(Int.max) rounds up to 2^63; the conversion below must
        // exclude that value, while -2^63 is exactly representable.
        if value >= Double(Int.max) { return .max }
        if value <= Double(Int.min) { return .min }
        return Int(value)
    }

    private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? (rhs < 0 ? .min : .max) : sum
    }

    private static func saturatingSubtract(_ lhs: Int, _ rhs: Int) -> Int {
        let (difference, overflow) = lhs.subtractingReportingOverflow(rhs)
        return overflow ? (rhs > 0 ? .min : .max) : difference
    }

    @inline(__always)
    private static func pointCost(
        _ primary: RouteAlignmentSample,
        _ comparison: RouteAlignmentSample,
        _ policy: RouteAlignmentPolicy,
        spatialScale: Double
    ) -> Double {
        let dx = primary.xMeters - comparison.xMeters
        let dz = primary.zMeters - comparison.zMeters
        let dxSquared = dx * dx
        let dzSquared = dz * dz
        let sumOfSquares = dxSquared + dzSquared
        let separation = sumOfSquares.squareRoot()
        let scaledSeparation = separation / spatialScale
        let spatial = min(policy.maximumSpatialCost, scaledSeparation)

        var headingTerm = 0.0
        if let primaryHeading = primary.headingRadians, let comparisonHeading = comparison.headingRadians {
            let difference = primaryHeading - comparisonHeading
            var delta = abs(difference)
            if delta > Double.pi {
                let fullTurn = 2 * Double.pi
                delta = fullTurn - delta
            }
            let normalizedDelta = delta / Double.pi
            headingTerm = normalizedDelta * policy.headingPenaltyWeight
        }

        let progressDifference = primary.normalizedProgress - comparison.normalizedProgress
        let progressDelta = abs(progressDifference)
        let progressTerm = progressDelta * policy.progressPenaltyWeight
        let spatialAndHeading = spatial + headingTerm
        let total = spatialAndHeading + progressTerm
        return total.isFinite ? total : policy.maximumSpatialCost
    }

    // swiftlint:disable:next cyclomatic_complexity - one ordered operation; its stages share the band rows and the cost, step and warp arrays
    static func solve(
        primary: borrowing Span<RouteAlignmentSample>,
        comparison: borrowing Span<RouteAlignmentSample>,
        primaryRouteDistanceMeters: Double,
        comparisonRouteDistanceMeters: Double,
        effectiveSampleIntervalMeters: Double,
        policy: RouteAlignmentPolicy
    ) throws(RouteAlignmentDtwError) -> RouteAlignmentDtwPath {
        let n = primary.count
        let m = comparison.count
        guard n > 0, m > 0 else { throw .invalidInputContract }
        guard policy.hasFiniteSolverValues else { throw .invalidPolicy }

        let (count, countOverflow) = n.addingReportingOverflow(m)
        let (pathBound, pathBoundOverflow) = count.addingReportingOverflow(1)
        guard !countOverflow, !pathBoundOverflow,
              primaryRouteDistanceMeters.isFinite, primaryRouteDistanceMeters > 0,
              comparisonRouteDistanceMeters.isFinite, comparisonRouteDistanceMeters > 0,
              effectiveSampleIntervalMeters.isFinite, effectiveSampleIntervalMeters > 0
        else { throw .invalidInputContract }

        let primaryMaximum = policy.maximumUnmatchedDistance(forRouteDistance: primaryRouteDistanceMeters)
        let comparisonMaximum = policy.maximumUnmatchedDistance(forRouteDistance: comparisonRouteDistanceMeters)
        let maximumMeters = max(primaryMaximum, comparisonMaximum)
        let step = max(effectiveSampleIntervalMeters, 1)
        let quotient = maximumMeters / step
        let openSamples = max(1, saturatingInt(quotient.rounded(.down)))
        let longerCount = Double(max(n, m))
        let rawRadius = longerCount * policy.bandWidthFraction
        let fractionalRadius = saturatingInt(rawRadius.rounded(.up))
        let bandRadius = max(max(1, fractionalRadius), openSamples)

        // Budget gate one: the conservative rectangular estimate happens
        // before allocating even the packed row layout.
        let (doubledRadius, radiusOverflow) = bandRadius.multipliedReportingOverflow(by: 2)
        let (bandWidth, widthOverflow) = doubledRadius.addingReportingOverflow(1)
        let (estimated, estimateOverflow) = n.multipliedReportingOverflow(by: bandWidth)
        let maximumBandCells = max(0, policy.maximumBandCells)
        guard !radiusOverflow, !widthOverflow, !estimateOverflow, estimated <= maximumBandCells
        else { throw .resourceLimit }

        var rows: [Row] = []
        rows.reserveCapacity(n)
        let primarySpan = max(n - 1, 1)
        let comparisonSpan = max(m - 1, 1)
        let suffixThreshold = saturatingSubtract(n, openSamples)
        var total = 0
        for i in 0..<n {
            let rowPosition = Double(i)
            let normalizedRow = rowPosition / Double(primarySpan)
            let projectedColumn = normalizedRow * Double(comparisonSpan)
            let center = saturatingInt(projectedColumn)
            let start = max(0, saturatingSubtract(center, bandRadius))
            let end = min(m - 1, saturatingAdd(center, bandRadius))
            let expandedStart = i < openSamples ? 0 : start
            let expandedEnd = i >= suffixThreshold ? m - 1 : end
            let actualStart = min(expandedStart, start)
            let actualEnd = max(expandedEnd, end)
            rows.append(Row(start: actualStart, end: actualEnd, offset: total))
            // Nonnegative column bounds are at most m - 1; their
            // difference plus one fits in Int, even for an empty row.
            let cells = max(0, (actualEnd - actualStart) + 1)
            let (next, overflow) = total.addingReportingOverflow(cells)
            guard !overflow else { throw .resourceLimit }
            total = next
        }
        // Gate two must use the actual packed count: open ends can make it
        // exceed the rectangular estimate.
        guard total <= maximumBandCells else { throw .resourceLimit }

        var costs = [Double](repeating: unreachable, count: total)
        var steps = [UInt8](repeating: unset, count: total)
        var warpRuns = [UInt8](repeating: 0, count: total)
        let spatialScale = max(policy.spatialDistanceCostScaleMeters, 1)
        let quarterPenalty = policy.nonDiagonalStepPenalty * 0.25

        let first = rows[0]
        // Only the origin and the open prefix seed row zero. Later cells keep
        // the unreachable sentinel and an unset step.
        let firstPrimary = primary[0]
        costs[0] = pointCost(firstPrimary, comparison[0], policy, spatialScale: spatialScale)
        steps[0] = RouteAlignmentDtwStep.diagonal.rawValue
        let comparisonPrefix = min(first.end, openSamples)
        if comparisonPrefix > 0 {
            for j in 1...comparisonPrefix {
                let partial = costs[j - 1] + pointCost(firstPrimary, comparison[j], policy, spatialScale: spatialScale)
                costs[j] = partial + quarterPenalty
                steps[j] = RouteAlignmentDtwStep.comparisonOnly.rawValue
                warpRuns[j] = UInt8(clamping: Int(warpRuns[j - 1]) + 1)
            }
        }

        // Primary prefix seeds column zero before any regular transition.
        for i in 1..<n {
            let row = rows[i]
            guard row.start == 0, row.end >= 0, i <= openSamples else { continue }
            let previous = rows[i - 1].index(0)
            guard previous >= 0 else { continue }
            let partial = costs[previous] + pointCost(primary[i], comparison[0], policy, spatialScale: spatialScale)
            costs[row.offset] = partial + quarterPenalty
            steps[row.offset] = RouteAlignmentDtwStep.primaryOnly.rawValue
            warpRuns[row.offset] = UInt8(clamping: Int(warpRuns[previous]) + 1)
        }

        sweep(
            rows: rows, primary: primary, comparison: comparison, policy: policy,
            costs: &costs, steps: &steps, warpRuns: &warpRuns
        )

        var endPrimary = n - 1
        var endComparison = m - 1
        var endCost = unreachable
        var lowestEndTotal = unreachable
        let primaryFrom = max(0, saturatingSubtract(n - 1, openSamples))
        let comparisonFrom = max(0, saturatingSubtract(m - 1, openSamples))
        for i in primaryFrom..<n {
            let row = rows[i]
            let start = max(comparisonFrom, row.start)
            guard start <= row.end else { continue }
            // Only the columns inside the row's band can end the path. The
            // samples left behind on both routes have a cost; without it, an
            // early end is always the cheapest. The first of equal costs wins.
            for j in start...row.end {
                let candidate = costs[row.offset + (j - row.start)]
                let samplesLeft = Double((n - 1 - i) + (m - 1 - j))
                let endTotal = candidate + samplesLeft * policy.unmatchedEndSampleCost
                if endTotal < lowestEndTotal {
                    lowestEndTotal = endTotal
                    endCost = candidate
                    endPrimary = i
                    endComparison = j
                }
            }
        }

        guard endCost < unreachable, rows[endPrimary].index(endComparison) >= 0 else { throw .noPath }
        let path = try reconstruct(
            rows: rows, steps: steps, primary: endPrimary, comparison: endComparison, pathBound: pathBound
        )
        return RouteAlignmentDtwPath(cells: path, bandRadius: bandRadius, bandCellCount: total, bestEndCost: endCost)
    }

    /// Fills every cell after the seeded first row and column.
    // swiftlint:disable:next cyclomatic_complexity - one inner loop over the three transitions
    private static func sweep(
        rows: [Row],
        primary: borrowing Span<RouteAlignmentSample>,
        comparison: borrowing Span<RouteAlignmentSample>,
        policy: RouteAlignmentPolicy,
        costs: inout [Double],
        steps: inout [UInt8],
        warpRuns: inout [UInt8]
    ) {
        guard rows.count > 1 else { return }
        let spatialScale = max(policy.spatialDistanceCostScaleMeters, 1)
        let maximumWarpRun = max(0, policy.maximumConsecutiveWarpSteps)

        // Rows and columns are visited in ascending order, and a transition
        // replaces the best one only when it costs strictly less. Row offsets
        // are loaded once per row.
        for i in 1..<rows.count {
            let row = rows[i]
            let above = rows[i - 1]
            let start = max(1, row.start)
            guard start <= row.end else { continue }
            let primarySample = primary[i]
            for j in start...row.end {
                let cell = row.offset + (j - row.start)
                let stepCost = pointCost(primarySample, comparison[j], policy, spatialScale: spatialScale)
                var best = unreachable
                var bestStep = RouteAlignmentDtwStep.diagonal.rawValue
                var bestWarp: UInt8 = 0

                let diagonal = above.index(j - 1)
                if diagonal >= 0, costs[diagonal] < unreachable {
                    let candidate = costs[diagonal] + stepCost
                    if candidate < best {
                        best = candidate
                    }
                }

                let vertical = above.index(j)
                if vertical >= 0, costs[vertical] < unreachable {
                    let run = Int(warpRuns[vertical]) + 1
                    if run <= maximumWarpRun {
                        let partial = costs[vertical] + stepCost
                        let candidate = partial + policy.nonDiagonalStepPenalty
                        if candidate < best {
                            best = candidate
                            bestStep = RouteAlignmentDtwStep.primaryOnly.rawValue
                            bestWarp = UInt8(clamping: run)
                        }
                    }
                }

                if j > row.start, costs[cell - 1] < unreachable {
                    let run = Int(warpRuns[cell - 1]) + 1
                    if run <= maximumWarpRun {
                        let partial = costs[cell - 1] + stepCost
                        let candidate = partial + policy.nonDiagonalStepPenalty
                        if candidate < best {
                            best = candidate
                            bestStep = RouteAlignmentDtwStep.comparisonOnly.rawValue
                            bestWarp = UInt8(clamping: run)
                        }
                    }
                }

                costs[cell] = best
                steps[cell] = bestStep
                warpRuns[cell] = bestWarp
            }
        }
    }

    /// Matches the whole shorter route to a continuous part of the longer one.
    /// The start and the end on the longer route are free, and there is no
    /// band and no progress term. When several parts fit about equally well,
    /// such as laps, each one is returned, in route order. In the cells,
    /// `primaryIndex` is an index of the shorter route.
    static func solvePart(
        shorter: borrowing Span<RouteAlignmentSample>,
        longer: borrowing Span<RouteAlignmentSample>,
        policy: RouteAlignmentPolicy
    ) throws(RouteAlignmentDtwError) -> [[RouteAlignmentDtwCell]] {
        let n = shorter.count
        let m = longer.count
        guard n > 0, m > 0 else { throw .invalidInputContract }
        guard policy.hasFiniteSolverValues else { throw .invalidPolicy }
        let (total, overflow) = n.multipliedReportingOverflow(by: m)
        guard !overflow, total <= max(0, policy.maximumBandCells) else { throw .resourceLimit }

        var policy = policy
        policy.progressPenaltyWeight = 0
        let spatialScale = max(policy.spatialDistanceCostScaleMeters, 1)
        let rows = (0..<n).map { Row(start: 0, end: m - 1, offset: $0 * m) }
        var costs = [Double](repeating: unreachable, count: total)
        var steps = [UInt8](repeating: unset, count: total)
        var warpRuns = [UInt8](repeating: 0, count: total)
        for j in 0..<m {
            costs[j] = pointCost(shorter[0], longer[j], policy, spatialScale: spatialScale)
            steps[j] = RouteAlignmentDtwStep.diagonal.rawValue
        }
        for i in 1..<n where i <= policy.maximumConsecutiveWarpSteps {
            let partial = costs[(i - 1) * m] + pointCost(shorter[i], longer[0], policy, spatialScale: spatialScale)
            costs[i * m] = partial + policy.nonDiagonalStepPenalty
            steps[i * m] = RouteAlignmentDtwStep.primaryOnly.rawValue
            warpRuns[i * m] = UInt8(clamping: i)
        }
        sweep(
            rows: rows, primary: shorter, comparison: longer, policy: policy,
            costs: &costs, steps: &steps, warpRuns: &warpRuns
        )

        let tolerance = Double(n) * policy.equalPartCostPerSample
        let ends = goodEnds(costs[((n - 1) * m)...], tolerance: tolerance)
        guard !ends.isEmpty else { throw .noPath }
        var parts: [[RouteAlignmentDtwCell]] = []
        for end in ends {
            parts.append(try reconstruct(
                rows: rows, steps: steps, primary: n - 1, comparison: end, pathBound: n + m + 1, hasFreeStart: true
            ))
        }
        return parts
    }

    /// The cheapest column of each group of neighbouring columns whose costs
    /// are all within `tolerance` of the lowest cost.
    private static func goodEnds(_ lastRow: ArraySlice<Double>, tolerance: Double) -> [Int] {
        guard let lowest = lastRow.min(), lowest < unreachable else { return [] }
        return lastRow.indices.split { lastRow[$0] > lowest + tolerance }.compactMap { group in
            group.min { lastRow[$0] < lastRow[$1] }.map { $0 - lastRow.startIndex }
        }
    }

    private static func reconstruct(
        rows: [Row], steps: [UInt8], primary: Int, comparison: Int, pathBound: Int, hasFreeStart: Bool = false
    ) throws(RouteAlignmentDtwError) -> [RouteAlignmentDtwCell] {
        var i = primary
        var j = comparison
        // Each step strictly reduces i + j, so a correct path reaches the
        // origin (or an unset cell) before pathBound; never append beyond
        // that proven upper bound.
        var invalidStep = false
        var result: [RouteAlignmentDtwCell] = []
        result.reserveCapacity(pathBound)
        while result.count < pathBound {
            let index = rows[i].index(j)
            if index < 0 || steps[index] == unset { break }
            guard let step = RouteAlignmentDtwStep(rawValue: steps[index]) else {
                invalidStep = true
                break
            }
            result.append(RouteAlignmentDtwCell(primaryIndex: i, comparisonIndex: j, step: step))
            if i == 0 && (hasFreeStart || j == 0) { break }

            switch step {
            case .diagonal:
                i = max(0, i - 1)
                j = max(0, j - 1)
            case .primaryOnly:
                if i == 0 { invalidStep = true } else { i -= 1 }
            case .comparisonOnly:
                if j == 0 { invalidStep = true } else { j -= 1 }
            }
            if invalidStep { break }
            // The origin is always seeded with the diagonal step, so the
            // next iteration appends it and stops.
        }
        guard !invalidStep else { throw .internalFailure }
        guard !result.isEmpty else { throw .noPath }
        result.reverse()
        return result
    }
}
