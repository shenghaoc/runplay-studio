import Accelerate
import Foundation

/// Distance strategy used when normalizing imported route points.
public enum RouteDistancePolicy: Sendable {
    /// Recompute cumulative distance from coordinates.
    case computeFromCoordinates
    /// Use supplied cumulative distances only when the complete series is valid.
    case useSuppliedDistancesWhenValid
    /// Use a supplied series for each segment that is complete and monotonic;
    /// recompute only invalid segments from their coordinates.
    case useSuppliedDistancesPerSegment
    /// Preserve only the explicitly proven device-distance segments.
    case useSuppliedDistancesForSegments(Set<Int>)
}

package enum RouteTimestampResolver {
    /// Keeps each known timestamp, spaces the unknown ones between two known
    /// ones evenly, and puts those before the first and after the last one
    /// second apart. Returns nil when no timestamp is known.
    package static func resolve(_ timestamps: [Date?]) -> [Date]? {
        var indices = timestamps.indices.filter { timestamps[$0] != nil }
        guard let first = indices.first, let last = indices.last, let start = timestamps[first] else { return nil }
        // The interpolation below needs two values.
        guard timestamps.count > 1 else { return [start] }

        var seconds = indices.compactMap { timestamps[$0]?.timeIntervalSince(start) }
        if first > 0 {
            indices.insert(0, at: 0)
            seconds.insert(-Double(first), at: 0)
        }
        if last + 1 < timestamps.count, let end = seconds.last {
            indices.append(timestamps.count - 1)
            seconds.append(end + Double(timestamps.count - 1 - last))
        }
        let resolved: [Double] = vDSP.linearInterpolate(values: seconds, atIndices: indices.map(Double.init))
        return zip(timestamps, resolved).map { known, seconds in known ?? start.addingTimeInterval(seconds) }
    }
}
