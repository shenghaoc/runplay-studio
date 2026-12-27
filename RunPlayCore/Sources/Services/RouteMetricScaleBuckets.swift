import Foundation

/// Why a scale and its buckets could not be computed.
enum RouteMetricScaleBucketError: Error, Equatable {
    /// The values and weights differ in count, or a weight is NaN or negative.
    case invalidInputContract
    /// More intervals than `RouteLimits.maxRouteInputSamples`.
    case resourceLimit
}

/// The numeric scale of one route metric, and each interval's place on it.
///
/// Pace, heart rate, power and corrected elevation all use it. The scale is
/// three distance-weighted quantiles of the interval values; each interval
/// with a value is then normalized on the scale and given a colour bucket.
enum RouteMetricScaleBuckets {
    struct NumericScale: Equatable, Sendable {
        let lowerBound: Double
        let median: Double
        let upperBound: Double
    }

    struct Assignment: Equatable, Sendable {
        let normalizedValue: Double?
        let bucketIndex: Int?
    }

    struct Result: Sendable {
        let scale: NumericScale?
        let assignments: [Assignment]
        let validCoverageDistanceMeters: Double
        let validIntervalCount: Int
        let noDataIntervalCount: Int
    }

    private typealias WeightedSample = DistanceWeightedStatistics.WeightedSample

    /// The intervals with a finite metric value and a positive weight, their
    /// total weight, and their count. A NaN or negative weight is refused.
    private static func validSamples(
        metricValues: [Double?], weightsMeters: [Double], stride: Int, isCancelled: @Sendable () -> Bool
    ) throws -> (samples: [WeightedSample], coverage: Double, count: Int) {
        var samples: [WeightedSample] = []
        samples.reserveCapacity(metricValues.count)
        var validCoverage = 0.0
        var validCount = 0

        for index in metricValues.indices {
            if index.isMultiple(of: stride), isCancelled() { throw CancellationError() }
            let weight = weightsMeters[index]
            // Production weights are non-negative interval distances from
            // max(0, end - start). Positive infinity is valid for coverage.
            if weight.isNaN || weight < 0 {
                throw RouteMetricScaleBucketError.invalidInputContract
            }
            guard let value = metricValues[index], value.isFinite, weight > 0 else {
                continue
            }
            samples.append(WeightedSample(value: value, weight: weight))
            validCoverage += weight
            validCount += 1
        }
        return (samples, validCoverage, validCount)
    }

    /// The weighted lower, median and upper scale, when there are enough
    /// valid intervals and the scale spans at least the minimum.
    private static func numericScale(
        _ samples: [WeightedSample], validCount: Int, minimumValidIntervalCount: Int,
        lowerQuantile: Double, upperQuantile: Double, minimumScaleSpan: Double
    ) -> NumericScale? {
        guard validCount >= minimumValidIntervalCount else { return nil }
        let quantiles = DistanceWeightedStatistics.weightedQuantiles(
            samples, quantiles: [lowerQuantile, 0.5, upperQuantile]
        )
        guard let lower = quantiles[0], let median = quantiles[1], let upper = quantiles[2],
              abs(upper - lower) + 1e-12 >= max(0, minimumScaleSpan)
        else { return nil }
        return NumericScale(lowerBound: lower, median: median, upperBound: upper)
    }

    /// Each interval's normalized value and bucket under the scale; an
    /// interval without a value, or without a scale, has no data.
    private static func assignBuckets(
        metricValues: [Double?], scale: NumericScale?, bucketCount: Int, stride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws -> (assignments: [Assignment], noDataCount: Int) {
        var assignments: [Assignment] = []
        assignments.reserveCapacity(metricValues.count)
        var noDataCount = 0
        for (index, value) in metricValues.enumerated() {
            if index.isMultiple(of: stride), isCancelled() { throw CancellationError() }
            if let value, let scale {
                let normalized = normalize(value: value, scale: scale)
                assignments.append(Assignment(
                    normalizedValue: normalized,
                    bucketIndex: bucketIndex(normalized: normalized, bucketCount: bucketCount)
                ))
            } else {
                assignments.append(Assignment(normalizedValue: nil, bucketIndex: nil))
                noDataCount += 1
            }
        }
        return (assignments, noDataCount)
    }

    static func assign(
        metricValues: [Double?],
        weightsMeters: [Double],
        lowerQuantile: Double,
        upperQuantile: Double,
        minimumScaleSpan: Double,
        minimumValidIntervalCount: Int,
        bucketCount: Int,
        cancellationCheckStride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws -> Result {
        guard metricValues.count == weightsMeters.count else {
            throw RouteMetricScaleBucketError.invalidInputContract
        }
        guard metricValues.count <= RouteLimits.maxRouteInputSamples else {
            throw RouteMetricScaleBucketError.resourceLimit
        }
        let stride = max(1, cancellationCheckStride)
        if isCancelled() { throw CancellationError() }

        let valid = try validSamples(
            metricValues: metricValues, weightsMeters: weightsMeters, stride: stride, isCancelled: isCancelled
        )
        let validCoverage = valid.coverage
        let validCount = valid.count

        let scale = numericScale(
            valid.samples, validCount: validCount, minimumValidIntervalCount: minimumValidIntervalCount,
            lowerQuantile: lowerQuantile, upperQuantile: upperQuantile, minimumScaleSpan: minimumScaleSpan
        )

        let (assignments, noDataCount) = try assignBuckets(
            metricValues: metricValues, scale: scale, bucketCount: bucketCount, stride: stride,
            isCancelled: isCancelled
        )

        return Result(
            scale: scale,
            assignments: assignments,
            validCoverageDistanceMeters: validCoverage,
            validIntervalCount: validCount,
            noDataIntervalCount: noDataCount
        )
    }

    private static func normalize(value: Double, scale: NumericScale) -> Double {
        guard value.isFinite else { return 0.5 }
        let span = scale.upperBound - scale.lowerBound
        guard span.isFinite, abs(span) > 1e-12 else { return 0.5 }
        let clamped = min(
            max(value, min(scale.lowerBound, scale.upperBound)),
            max(scale.lowerBound, scale.upperBound)
        )
        let normalized = (clamped - scale.lowerBound) / span
        return min(1, max(0, normalized))
    }

    private static func bucketIndex(normalized: Double, bucketCount: Int) -> Int {
        let count = max(2, bucketCount)
        let clamped = min(1, max(0, normalized))
        if clamped >= 1 { return count - 1 }
        return min(count - 1, Int(clamped * Double(count)))
    }
}
