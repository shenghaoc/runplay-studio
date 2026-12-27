import Accelerate

/// Route metric aggregates shared by every recorded-lap query.
///
/// `TimeWeightedMeanIndex` provides O(1) range averages by the same rule as the
/// summary and the splits.
struct RecordedLapMetricIndex: Sendable {
    private let pointCount: Int
    private let heartRates: TimeWeightedMeanIndex
    private let cadences: TimeWeightedMeanIndex
    /// The valid heart rate of each point, or minus infinity. Never NaN.
    private let heartRateValues: [Double]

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

        var heartRates = TimeWeightedMeanIndex(capacity: routePoints.count)
        var cadences = TimeWeightedMeanIndex(capacity: routePoints.count)
        var heartRateValues: [Double] = []
        heartRateValues.reserveCapacity(routePoints.count)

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
            heartRateValues.append(heartRate ?? -.infinity)
        }

        self.heartRates = heartRates
        self.cadences = cadences
        self.heartRateValues = heartRateValues
    }

    func heartRateStatistics(in sourceRange: Range<Int>) -> (average: Double?, maximum: Double?) {
        let range = clamped(sourceRange)
        let maximum = range.isEmpty ? -.infinity : vDSP.maximum(heartRateValues[range])
        return (heartRates.mean(in: range), maximum.isFinite ? maximum : nil)
    }

    func averageCadence(in sourceRange: Range<Int>) -> Double? {
        cadences.mean(in: clamped(sourceRange))
    }

    private func clamped(_ range: Range<Int>) -> Range<Int> {
        let lower = min(max(0, range.lowerBound), pointCount)
        let upper = min(max(lower, range.upperBound), pointCount)
        return lower..<upper
    }
}
