import Accelerate
import Foundation

/// Distance-weighted statistics without expanding values into repeated arrays.
public enum DistanceWeightedStatistics: Sendable {

    /// A single sample with a non-negative weight (typically interval distance).
    public struct WeightedSample: Hashable, Sendable {
        public let value: Double
        public let weight: Double

        public init(value: Double, weight: Double) {
            self.value = value
            self.weight = weight
        }
    }

    /// Deterministic distance-weighted quantile in `0...1`.
    ///
    /// The first value, in ascending order, whose cumulative weight reaches the
    /// quantile or falls short of it by at most 1e-12, measured after the
    /// weights are divided by the largest one. Samples with a non-finite value,
    /// or a weight that is not finite and positive, are ignored. Nil when none
    /// remain or `quantile` is not finite.
    public static func weightedQuantile(
        _ samples: [WeightedSample],
        quantile: Double
    ) -> Double? {
        weightedQuantiles(samples, quantiles: [quantile])[0]
    }

    /// `weightedQuantile` for several quantiles, with one sort of the samples.
    public static func weightedQuantiles(
        _ samples: [WeightedSample],
        quantiles: [Double]
    ) -> [Double?] {
        var finite: [WeightedSample] = []
        finite.reserveCapacity(samples.count)

        for sample in samples {
            guard sample.value.isFinite,
                  sample.weight.isFinite,
                  sample.weight > 0
            else { continue }
            finite.append(sample)
        }

        guard !finite.isEmpty else { return quantiles.map { _ in nil } }

        finite.sort { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.weight < rhs.weight
        }

        // Scale by the largest finite weight so summing several very large
        // weights cannot overflow to infinity and skew the CDF boundary.
        // The division stays scalar: `vDSP.divide` rounds differently, and a
        // last-bit change could move the quantile to the neighbouring sample.
        let weights = finite.map(\.weight)
        let maximumWeight = vDSP.maximum(weights)
        let cumulative = vDSP.prefixSums(weights.map { $0 / maximumWeight }).dropFirst()
        let total = cumulative.last ?? 0

        return quantiles.map { quantile in
            // NaN/inf must not propagate through min/max clamping into the CDF target.
            guard quantile.isFinite else { return nil }
            let target = min(1.0, max(0.0, quantile)) * total
            for (sample, weightSoFar) in zip(finite, cumulative) where weightSoFar + 1e-12 >= target {
                return sample.value
            }
            return finite.last?.value
        }
    }

    public static func weightedMedian(_ samples: [WeightedSample]) -> Double? {
        weightedQuantile(samples, quantile: 0.5)
    }

    /// Distance-weighted median of discrete bucket indices.
    public static func weightedMedianBucket(
        values: [(bucket: Int, weight: Double)]
    ) -> Int? {
        let samples = values.compactMap { entry -> WeightedSample? in
            guard entry.weight.isFinite, entry.weight > 0 else { return nil }
            return WeightedSample(value: Double(entry.bucket), weight: entry.weight)
        }
        guard let median = weightedMedian(samples) else { return nil }
        return Int(median.rounded())
    }
}
