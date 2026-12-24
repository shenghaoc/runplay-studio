import Accelerate
import Foundation

/// Speed over the 15 seconds around each route point: what the charts, replay
/// and comparison show for pace and speed.
///
/// A point's value is the time-weighted mean speed of the window centred on
/// it, clipped to its route segment. A step between two points has the speed of
/// the point that ends it and counts for the time it overlaps the window, so
/// the point spacing does not change the result. A step without a speed counts
/// for nothing. A zero counts as zero.
///
/// The series is derived with `WorkoutAnalysisContext` and never stored. The
/// speed and pace of a `RoutePoint` stay as they were recorded or derived.
public struct SmoothedSpeedSeries: Sendable {

    /// The whole window, half of it on each side of the point.
    public static let windowSeconds = 15.0

    /// A pace this slow or slower is standing still, not a pace.
    static let slowestPaceSecondsPerKilometer = 3_600.0

    /// Metres per second at each route point.
    public let speeds: [Double?]

    private let timeline: WorkoutTimeline

    init(timeline: WorkoutTimeline) {
        self.timeline = timeline
        speeds = Self.windowMeans(points: timeline.routePoints, elapsed: timeline.elapsedSecondsByPoint)
    }

    /// Seconds per kilometre at each route point.
    public var paces: [Double?] {
        speeds.map(Self.pace(forSpeed:))
    }

    /// The pace of a speed, or nil when it is too slow to be one.
    public static func pace(forSpeed speed: Double?) -> Double? {
        guard let speed, speed > 0 else { return nil }
        let pace = 1_000 / speed
        return pace < slowestPaceSecondsPerKilometer ? pace : nil
    }

    // MARK: - Between points

    /// The speed at an elapsed time at or after a route point and before the
    /// next one. It is interpolated inside a route segment. In a recording gap
    /// the last value holds.
    func speed(atPointIndex index: Int, elapsedSeconds: Double) -> Double? {
        guard speeds.indices.contains(index) else { return nil }
        let elapsed = timeline.elapsedSecondsByPoint
        let points = timeline.routePoints
        let next = index + 1
        guard elapsedSeconds > elapsed[index],
              next < points.count,
              points[next].routeSegmentIndex == points[index].routeSegmentIndex,
              elapsed[next] > elapsed[index]
        else {
            return speeds[index]
        }
        let fraction = (elapsedSeconds - elapsed[index]) / (elapsed[next] - elapsed[index])
        guard fraction < 1 else { return speeds[next] }
        guard let before = speeds[index], let after = speeds[next] else { return nil }
        return before + fraction * (after - before)
    }

    /// The speed at a cumulative distance, at the point and time replay seeks to.
    public func speed(atDistance distance: Double) -> Double? {
        guard let sample = timeline.distanceSample(at: distance, boundary: .rangeEnd) else { return nil }
        return speed(atPointIndex: sample.pointIndex, elapsedSeconds: sample.elapsedSeconds)
    }

    /// The pace at a cumulative distance, from the speed there.
    public func pace(atDistance distance: Double) -> Double? {
        Self.pace(forSpeed: speed(atDistance: distance))
    }

    // MARK: - Building the series

    /// Running totals of the measured time and distance turn each window into
    /// two subtractions, so the work is linear in the points.
    private static func windowMeans(points: [RoutePoint], elapsed: [Double]) -> [Double?] {
        guard !points.isEmpty else { return [] }
        let totals = runningTotals(points: points, elapsed: elapsed)
        let edges = windowEdges(points: points, elapsed: elapsed)

        func overlap(_ totals: [Double]) -> [Double] {
            vDSP.subtract(
                vDSP.linearInterpolate(elementsOf: totals, using: edges.ends),
                vDSP.linearInterpolate(elementsOf: totals, using: edges.starts)
            )
        }
        let seconds = overlap(totals.seconds)
        let metres = overlap(totals.metres)

        return points.indices.map { index in
            guard edges.spansTime[index] else { return validSpeed(points[index]) }
            // Below a microsecond only rounding is left of the subtraction.
            guard seconds[index] > 1e-6 else { return nil }
            return max(0, metres[index] / seconds[index])
        }
    }

    /// The time and distance measured up to each point, counting only steps
    /// inside one route segment that have a speed. One extra element pads the
    /// end, because interpolation reads the element after the index.
    private static func runningTotals(
        points: [RoutePoint], elapsed: [Double]
    ) -> (seconds: [Double], metres: [Double]) {
        var seconds = [Double](repeating: 0, count: points.count)
        var metres = seconds
        for index in points.indices.dropFirst()
        where points[index].routeSegmentIndex == points[index - 1].routeSegmentIndex {
            guard let speed = validSpeed(points[index]) else { continue }
            let step = elapsed[index] - elapsed[index - 1]
            seconds[index - 1] = step
            metres[index - 1] = speed * step
        }
        return (vDSP.prefixSums(seconds), vDSP.prefixSums(metres))
    }

    /// Each window's edges as fractional point indices, and whether the
    /// point's route segment spans any time.
    private static func windowEdges(
        points: [RoutePoint], elapsed: [Double]
    ) -> (starts: [Double], ends: [Double], spansTime: [Bool]) {
        var starts: [Double] = []
        var ends: [Double] = []
        var spansTime: [Bool] = []
        starts.reserveCapacity(points.count)
        ends.reserveCapacity(points.count)
        spansTime.reserveCapacity(points.count)

        var first = 0
        while first < points.count {
            let segment = points[first].routeSegmentIndex
            let last = (points[first...].firstIndex { $0.routeSegmentIndex != segment } ?? points.count) - 1
            var startCursor = first
            var endCursor = first
            for index in first...last {
                starts.append(position(
                    of: max(elapsed[index] - windowSeconds / 2, elapsed[first]),
                    in: elapsed, upTo: last, cursor: &startCursor
                ))
                ends.append(position(
                    of: min(elapsed[index] + windowSeconds / 2, elapsed[last]),
                    in: elapsed, upTo: last, cursor: &endCursor
                ))
                spansTime.append(elapsed[last] > elapsed[first])
            }
            first = last + 1
        }
        return (starts, ends, spansTime)
    }

    /// The fractional index of a time in a segment's elapsed times. The times
    /// asked for never decrease, so the cursor only moves forward.
    private static func position(
        of time: Double, in elapsed: [Double], upTo last: Int, cursor: inout Int
    ) -> Double {
        while cursor < last, elapsed[cursor + 1] <= time { cursor += 1 }
        guard cursor < last else { return Double(last) }
        return Double(cursor) + (time - elapsed[cursor]) / (elapsed[cursor + 1] - elapsed[cursor])
    }

    private static func validSpeed(_ point: RoutePoint) -> Double? {
        guard let speed = point.speedMetersPerSecond, speed.isFinite, speed >= 0 else { return nil }
        return speed
    }
}
