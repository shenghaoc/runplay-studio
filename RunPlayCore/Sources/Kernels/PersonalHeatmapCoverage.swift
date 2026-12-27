import Darwin

/// The failure per-workout heatmap coverage can report. The kernel returns
/// exactly the cells it found, so there is no buffer or capacity failure.
enum PersonalHeatmapCoverageError: Error, Equatable {
    case invalidConfiguration
}

struct PersonalHeatmapRouteSample: Sendable {
    var latitude: Double
    var longitude: Double
    var routeSegmentIndex: Int64

    init(latitude: Double = 0, longitude: Double = 0, routeSegmentIndex: Int64 = 0) {
        self.latitude = latitude
        self.longitude = longitude
        self.routeSegmentIndex = routeSegmentIndex
    }
}

struct PersonalHeatmapCellIndex: Sendable, Equatable {
    var x: Int64
    var y: Int64

    init(x: Int64 = 0, y: Int64 = 0) {
        self.x = x
        self.y = y
    }
}

struct PersonalHeatmapCoverageResult: Sendable {
    var validProjectedPointCount: UInt64 = 0
    var effectiveSegmentCount: UInt64 = 0
    var invalidIntervalCount: UInt64 = 0
    /// De-duplicated cells, strictly ascending by `(y, x)`.
    var cells: [PersonalHeatmapCellIndex] = []

    init() {}
}

enum PersonalHeatmapCoverage {
    static let maximumLatitudeDegrees = 85.05112878

    private static let halfWorldMeters = Double.pi * GeoDistance.earthRadiusMeters

    private struct ProjectedSample {
        var x: Double
        var y: Double
        var effectiveSegment: UInt64
    }

    private static func project(latitude: Double, longitude: Double) -> (x: Double, y: Double)? {
        guard GeoDistance.isValidCoordinate(lat: latitude, lon: longitude) else { return nil }

        let lat = min(max(latitude, -maximumLatitudeDegrees), maximumLatitudeDegrees)
        var lon = fmod(longitude, 360.0)
        if lon <= -180.0 {
            lon += 360.0
        } else if lon > 180.0 {
            lon -= 360.0
        }

        let latRad = lat * Double.pi / 180.0
        let lonRad = lon * Double.pi / 180.0
        let radius = GeoDistance.earthRadiusMeters

        let x = radius * lonRad
        let y = radius * log(tan(Double.pi / 4.0 + latRad / 2.0))
        if !x.isFinite || !y.isFinite { return nil }
        return (x, y)
    }

    /// Returns `nil` for a nonfinite input, a nonpositive cell size, or a
    /// quotient outside `Int64`.
    private static func cellIndex(_ projected: Double, _ cellSizeMeters: Double) -> Int64? {
        if !projected.isFinite || !cellSizeMeters.isFinite || cellSizeMeters <= 0.0 { return nil }
        let clamped = min(max(projected, -halfWorldMeters), halfWorldMeters)
        let quotient = (clamped / cellSizeMeters).rounded(.down)
        if !quotient.isFinite || quotient < -9_223_372_036_854_775_808.0
            || quotient >= 9_223_372_036_854_775_808.0 {
            return nil
        }
        return Int64(quotient)
    }

    /// The cells a route has visited, with repeats until the next `sortAndDropRepeats`.
    private struct VisitedCells {
        private(set) var cells: [PersonalHeatmapCellIndex] = []
        /// The count at which the repeats are dropped. It bounds the memory of
        /// a route that crosses the same cells many times: the list never holds
        /// more than the larger of 65,536 cells and twice the distinct cells.
        private var limit = minimumLimit
        private static let minimumLimit = 65_536

        init(capacity: Int) {
            cells.reserveCapacity(capacity)
        }

        /// Records a visited cell. A route stays in one cell for many points,
        /// so a repeat of the last cell is dropped here.
        @inline(__always)
        mutating func visit(x: Int64, y: Int64) {
            let cell = PersonalHeatmapCellIndex(x: x, y: y)
            if cells.last == cell { return }
            cells.append(cell)
            if cells.count >= limit {
                sortAndDropRepeats()
                limit = max(Self.minimumLimit, 2 * cells.count)
            }
        }

        /// Leaves each visited cell once, ascending by `(y, x)`.
        mutating func sortAndDropRepeats() {
            cells.sort { lhs, rhs in
                if lhs.y != rhs.y { return lhs.y < rhs.y }
                return lhs.x < rhs.x
            }
            var kept = 0
            for index in cells.indices where kept == 0 || cells[index] != cells[kept - 1] {
                cells[kept] = cells[index]
                kept += 1
            }
            cells.removeSubrange(kept...)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity - one ordered operation; the cell cursor, boundary distances and cell count advance together
    private static func supercoverGridTraversal(
        start: ProjectedSample, end: ProjectedSample, cellSizeMeters: Double,
        maximumCells: UInt, visited: inout VisitedCells
    ) {
        if maximumCells < 1 { return }

        guard let startX = cellIndex(start.x, cellSizeMeters),
              let startY = cellIndex(start.y, cellSizeMeters) else { return }

        if start.x == end.x && start.y == end.y {
            visited.visit(x: startX, y: startY)
            return
        }

        guard let endX = cellIndex(end.x, cellSizeMeters),
              let endY = cellIndex(end.y, cellSizeMeters) else { return }

        if startX == endX && startY == endY {
            visited.visit(x: startX, y: startY)
            return
        }

        var x = startX
        var y = startY

        let dx = end.x - start.x
        let dy = end.y - start.y

        let stepX: Int64 = dx > 0 ? 1 : (dx < 0 ? -1 : 0)
        let stepY: Int64 = dy > 0 ? 1 : (dy < 0 ? -1 : 0)

        let tDeltaX = stepX == 0 ? Double.infinity : abs(cellSizeMeters / dx)
        let tDeltaY = stepY == 0 ? Double.infinity : abs(cellSizeMeters / dy)

        // `index` is at most 2^63 - 1024 (the largest double below 2^63), so
        // `index + 1` cannot overflow.
        // Called only with a step that is not zero.
        func nextBoundary(_ index: Int64, _ step: Int64, _ cellSize: Double) -> Double {
            Double(step > 0 ? index + 1 : index) * cellSize
        }

        var tMaxX = 0.0
        if stepX == 0 {
            tMaxX = Double.infinity
        } else {
            let boundary = nextBoundary(x, stepX, cellSizeMeters)
            tMaxX = (boundary - start.x) / dx
            if tMaxX < 0.0 { tMaxX = 0.0 }
        }

        var tMaxY = 0.0
        if stepY == 0 {
            tMaxY = Double.infinity
        } else {
            let boundary = nextBoundary(y, stepY, cellSizeMeters)
            tMaxY = (boundary - start.y) / dy
            if tMaxY < 0.0 { tMaxY = 0.0 }
        }

        // `lastX`/`lastY` are the last cell this interval produced, and
        // `produced` is how many it has produced.
        var lastX = x
        var lastY = y
        var produced: UInt = 1
        visited.visit(x: x, y: y)

        var iterations: UInt = 0
        while (x != endX || y != endY) && iterations < maximumCells {
            iterations += 1

            if tMaxX == tMaxY {
                tMaxX += tDeltaX
                tMaxY += tDeltaY
                x += stepX
                y += stepY
            } else if tMaxX < tMaxY {
                tMaxX += tDeltaX
                x += stepX
            } else {
                tMaxY += tDeltaY
                y += stepY
            }

            let nextT = min(tMaxX, tMaxY)
            if !nextT.isFinite && (x != endX || y != endY) {
                x = endX
                y = endY
            }

            if lastX != x || lastY != y {
                visited.visit(x: x, y: y)
                lastX = x
                lastY = y
                produced += 1
            }

            if tMaxX > 1.0000001 && tMaxY > 1.0000001 {
                if lastX != endX || lastY != endY {
                    visited.visit(x: endX, y: endY)
                    lastX = endX
                    lastY = endY
                    produced += 1
                }
                break
            }
        }

        if (lastX != endX || lastY != endY) && produced < maximumCells {
            visited.visit(x: endX, y: endY)
        }
    }

    /// Per-workout coverage: Web Mercator projection, grid-cell quantization,
    /// effective-segment gap breaking, supercover traversal, de-duplication and
    /// deterministic ordering, in one bulk call.
    static func compute(
        samples: Span<PersonalHeatmapRouteSample>,
        cellSizeMeters: Double,
        maximumIntervalMeters: Double,
        maximumCellsPerInterval: UInt
    ) throws(PersonalHeatmapCoverageError) -> PersonalHeatmapCoverageResult {
        if !cellSizeMeters.isFinite || cellSizeMeters <= 0.0
            || !maximumIntervalMeters.isFinite || maximumIntervalMeters <= 0.0
            || maximumCellsPerInterval < 1 {
            throw .invalidConfiguration
        }
        var result = PersonalHeatmapCoverageResult()
        let sampleCount = samples.count
        if sampleCount == 0 { return result }

        let (projected, effectiveSegment) = projectSamples(samples)

        result.validProjectedPointCount = UInt64(projected.count)
        result.effectiveSegmentCount = effectiveSegment

        var visited = VisitedCells(capacity: min(projected.count * 2, 4096))

        for point in projected {
            if let x = cellIndex(point.x, cellSizeMeters), let y = cellIndex(point.y, cellSizeMeters) {
                visited.visit(x: x, y: y)
            }
        }

        result.invalidIntervalCount = coverIntervals(
            projected, cellSizeMeters: cellSizeMeters, maximumIntervalMeters: maximumIntervalMeters,
            maximumCellsPerInterval: maximumCellsPerInterval, visited: &visited
        )

        visited.sortAndDropRepeats()
        result.cells = visited.cells
        return result
    }

    /// Projects every valid coordinate and numbers its effective segment: a
    /// new segment starts at the first point, after an unprojectable point, and
    /// where the source segment changes. Returns the points and the last
    /// effective segment number.
    private static func projectSamples(
        _ samples: Span<PersonalHeatmapRouteSample>
    ) -> (projected: [ProjectedSample], effectiveSegment: UInt64) {
        let sampleCount = samples.count
        var projected: [ProjectedSample] = []
        projected.reserveCapacity(sampleCount)

        var effectiveSegment: UInt64 = 0
        var previousSourceSegment: Int64 = 0
        var requiresNewSegment = true

        for index in 0..<sampleCount {
            let sample = samples[index]
            guard let point = project(latitude: sample.latitude, longitude: sample.longitude) else {
                requiresNewSegment = true
                continue
            }
            if requiresNewSegment || previousSourceSegment != sample.routeSegmentIndex {
                effectiveSegment += 1
            }
            projected.append(ProjectedSample(x: point.x, y: point.y, effectiveSegment: effectiveSegment))
            previousSourceSegment = sample.routeSegmentIndex
            requiresNewSegment = false
        }
        return (projected, effectiveSegment)
    }

    /// Covers each interval between consecutive points of one effective segment:
    /// a zero-length interval covers its point's cell, an interval longer than
    /// `maximumIntervalMeters` covers nothing, and any other interval is traversed.
    /// Returns the number of intervals that were too long.
    private static func coverIntervals(
        _ projected: [ProjectedSample], cellSizeMeters: Double, maximumIntervalMeters: Double,
        maximumCellsPerInterval: UInt, visited: inout VisitedCells
    ) -> UInt64 {
        var invalidIntervalCount: UInt64 = 0
        if projected.count > 1 {
            for index in 0..<(projected.count - 1) {
                let a = projected[index]
                let b = projected[index + 1]
                if a.effectiveSegment != b.effectiveSegment { continue }

                let dx = b.x - a.x
                let dy = b.y - a.y
                let length = (dx * dx + dy * dy).squareRoot()

                if length == 0.0 {
                    if let x = cellIndex(a.x, cellSizeMeters), let y = cellIndex(a.y, cellSizeMeters) {
                        visited.visit(x: x, y: y)
                    }
                    continue
                }
                if length > maximumIntervalMeters {
                    invalidIntervalCount += 1
                    continue
                }
                supercoverGridTraversal(
                    start: a, end: b, cellSizeMeters: cellSizeMeters,
                    maximumCells: maximumCellsPerInterval, visited: &visited
                )
            }
        }
        return invalidIntervalCount
    }
}
