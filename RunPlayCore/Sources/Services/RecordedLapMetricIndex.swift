import Foundation

/// Route metric aggregates shared by every recorded-lap query.
///
/// `TimeWeightedMeanIndex` provides O(1) range averages by the same rule as the
/// summary and the splits. The segment tree provides O(log n)
/// maximum-heart-rate queries without rescanning route points for each lap.
struct RecordedLapMetricIndex: Sendable {
    private let pointCount: Int
    private let heartRates: TimeWeightedMeanIndex
    private let cadences: TimeWeightedMeanIndex
    private let maximumHeartRateTree: [Double]
    private let maximumHeartRateLeafOffset: Int

    init(
        timeline: WorkoutTimeline,
        cancellationCheckStride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let routePoints = timeline.routePoints
        let activeSeconds = timeline.activeElapsedSecondsByPoint
        let elapsedSeconds = timeline.elapsedSecondsByPoint
        pointCount = routePoints.count
        let checkStride = max(1, cancellationCheckStride)

        var leafOffset = 1
        while leafOffset < routePoints.count {
            leafOffset *= 2
        }
        maximumHeartRateLeafOffset = leafOffset

        var heartRates = TimeWeightedMeanIndex(capacity: routePoints.count)
        var cadences = TimeWeightedMeanIndex(capacity: routePoints.count)
        var maximumTree = Array(repeating: -Double.infinity, count: leafOffset * 2)

        for index in routePoints.indices {
            if index % checkStride == 0, isCancelled() {
                throw CancellationError()
            }

            let point = routePoints[index]
            let heartRate = point.heartRateBPM.flatMap { MetricValidation.isValidHeartRate($0) ? $0 : nil }
            let cadence = point.cadence.flatMap { MetricValidation.isValidCadence($0) ? $0 : nil }
            heartRates.append(
                heartRate, clock: activeSeconds[index], elapsed: elapsedSeconds[index], segment: point.routeSegmentIndex
            )
            cadences.append(
                cadence, clock: activeSeconds[index], elapsed: elapsedSeconds[index], segment: point.routeSegmentIndex
            )
            if let heartRate {
                maximumTree[leafOffset + index] = heartRate
            }
        }

        if leafOffset > 1 {
            for node in stride(from: leafOffset - 1, through: 1, by: -1) {
                if node % checkStride == 0, isCancelled() {
                    throw CancellationError()
                }
                maximumTree[node] = max(maximumTree[node * 2], maximumTree[node * 2 + 1])
            }
        }

        self.heartRates = heartRates
        self.cadences = cadences
        maximumHeartRateTree = maximumTree
    }

    func heartRateStatistics(in sourceRange: Range<Int>) -> (average: Double?, maximum: Double?) {
        let range = clamped(sourceRange)
        return (heartRates.mean(in: range), maximumHeartRate(in: range))
    }

    func averageCadence(in sourceRange: Range<Int>) -> Double? {
        cadences.mean(in: clamped(sourceRange))
    }

    private func clamped(_ range: Range<Int>) -> Range<Int> {
        let lower = min(max(0, range.lowerBound), pointCount)
        let upper = min(max(lower, range.upperBound), pointCount)
        return lower..<upper
    }

    private func maximumHeartRate(in range: Range<Int>) -> Double? {
        var lower = range.lowerBound + maximumHeartRateLeafOffset
        var upper = range.upperBound + maximumHeartRateLeafOffset
        var maximum = -Double.infinity

        while lower < upper {
            if !lower.isMultiple(of: 2) {
                maximum = max(maximum, maximumHeartRateTree[lower])
                lower += 1
            }
            if !upper.isMultiple(of: 2) {
                upper -= 1
                maximum = max(maximum, maximumHeartRateTree[upper])
            }
            lower /= 2
            upper /= 2
        }

        return maximum.isFinite ? maximum : nil
    }
}
