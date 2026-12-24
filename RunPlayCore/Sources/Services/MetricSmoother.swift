import Foundation

/// Smooths heart rate and power over neighbouring route points. Pace and speed
/// use `SmoothedSpeedSeries`.
public struct MetricSmoother {

    /// Smooth running power values without compacting away route-point
    /// alignment. Does not smooth across route segment boundaries.
    public static func smoothPower(from points: [RoutePoint], windowSize: Int = 5) -> [Double?] {
        let window = max(1, windowSize)
        let halfWindow = window / 2
        var result: [Double?] = Array(repeating: nil, count: points.count)

        for index in points.indices {
            guard let current = points[index].powerWatts,
                  MetricValidation.isValidPower(current)
            else {
                continue
            }

            let segmentIndex = points[index].routeSegmentIndex

            let start = max(points.startIndex, index - halfWindow)
            let end = min(points.endIndex, index + halfWindow + 1)

            var sum = 0.0
            var count = 0

            for j in start..<end {
                let point = points[j]
                guard point.routeSegmentIndex == segmentIndex else { continue }
                guard let power = point.powerWatts,
                      MetricValidation.isValidPower(power)
                else {
                    continue
                }
                sum += power
                count += 1
            }

            guard count > 0 else { continue }
            result[index] = sum / Double(count)
        }

        return result
    }

    /// Smooth heart-rate values without compacting away route-point alignment.
    /// Does not smooth across route segment boundaries.
    public static func smoothHeartRate(from points: [RoutePoint], windowSize: Int = 5) -> [Double?] {
        let window = max(1, windowSize)
        let halfWindow = window / 2
        var result: [Double?] = Array(repeating: nil, count: points.count)

        for index in points.indices {
            guard let current = points[index].heartRateBPM,
                  MetricValidation.isValidHeartRate(current)
            else {
                continue
            }

            let segmentIndex = points[index].routeSegmentIndex

            let start = max(points.startIndex, index - halfWindow)
            let end = min(points.endIndex, index + halfWindow + 1)

            // ⚡ Bolt: Use an inline loop instead of .compactMap { ... }.reduce(0, +)
            // to avoid intermediate array allocations on every window slide (O(N)).
            var sum = 0.0
            var count = 0

            for j in start..<end {
                let point = points[j]
                // Don't smooth across segment boundaries.
                guard point.routeSegmentIndex == segmentIndex else { continue }
                guard let hr = point.heartRateBPM,
                      MetricValidation.isValidHeartRate(hr)
                else {
                    continue
                }
                sum += hr
                count += 1
            }

            guard count > 0 else { continue }
            result[index] = sum / Double(count)
        }

        return result
    }
}
