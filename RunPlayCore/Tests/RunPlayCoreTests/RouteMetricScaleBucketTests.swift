import Testing
@testable import RunPlayCore

@Suite struct RouteMetricScaleBucketTests {
    private typealias Result = RouteMetricScaleBuckets.Result

    /// One interval: its metric, or `nil` when it has none, and its weight.
    private struct Sample {
        var metric: Double?
        var weight: Double
    }

    private struct Policy {
        var lower = 0.0
        var upper = 1.0
        var span = 0.0
        var minimum = 1
        var buckets = 7
    }

    private static func sample(_ metric: Double?, _ weight: Double) -> Sample {
        Sample(metric: metric, weight: weight)
    }

    private static func assign(_ input: [Sample], _ policy: Policy = Policy()) throws -> Result {
        try RouteMetricScaleBuckets.assign(
            metricValues: input.map(\.metric),
            weightsMeters: input.map(\.weight),
            lowerQuantile: policy.lower,
            upperQuantile: policy.upper,
            minimumScaleSpan: policy.span,
            minimumValidIntervalCount: policy.minimum,
            bucketCount: policy.buckets,
            cancellationCheckStride: 1_024,
            isCancelled: { false }
        )
    }

    @Test func testInputContractAndPointLimit() throws {
        let empty = try Self.assign([])
        #expect(empty.assignments.isEmpty && empty.scale == nil)

        #expect(throws: RouteMetricScaleBucketError.invalidInputContract) {
            try Self.assign([Self.sample(1.0, -1.0)])
        }
        #expect(throws: RouteMetricScaleBucketError.invalidInputContract) {
            try Self.assign([Self.sample(1.0, Double.nan)])
        }
        #expect(throws: RouteMetricScaleBucketError.invalidInputContract) {
            try RouteMetricScaleBuckets.assign(
                metricValues: [1.0, 2.0], weightsMeters: [1.0],
                lowerQuantile: 0, upperQuantile: 1, minimumScaleSpan: 0,
                minimumValidIntervalCount: 1, bucketCount: 7,
                cancellationCheckStride: 1_024, isCancelled: { false }
            )
        }

        // The largest accepted profile gives every interval an assignment.
        // One interval more is refused.
        let ceiling = RouteLimits.maxRouteInputSamples
        var largest = [Sample](repeating: Self.sample(1.0, 1.0), count: ceiling)
        #expect(try Self.assign(largest).assignments.count == ceiling)
        largest.append(Self.sample(1.0, 1.0))
        #expect(throws: RouteMetricScaleBucketError.resourceLimit) { try Self.assign(largest) }
    }

    @Test func testQuantilesScaleAndWeights() throws {
        let input = [
            Self.sample(3.0, 1.0), Self.sample(1.0, 1.0), Self.sample(2.0, 2.0),
            Self.sample(2.0, 1.0), Self.sample(99.0, 0.0), Self.sample(nil, 3.0)
        ]
        var result = try Self.assign(input)
        var scale = try #require(result.scale)
        #expect(scale.lowerBound == 1.0, "quantile zero")
        #expect(scale.median == 2.0, "weighted median")
        #expect(scale.upperBound == 3.0, "quantile one")
        #expect(result.validIntervalCount == 4)
        #expect(result.validCoverageDistanceMeters == 5.0)
        #expect(result.assignments.count == input.count)

        result = try Self.assign(input, Policy(lower: -10.0, upper: 10.0))
        scale = try #require(result.scale)
        #expect(scale.lowerBound == 1.0 && scale.upperBound == 3.0, "finite quantiles clamp")
        #expect(try Self.assign(input, Policy(lower: Double.nan)).scale == nil, "NaN quantile: no scale")
        #expect(try Self.assign(input, Policy(upper: Double.infinity)).scale == nil, "infinite quantile: no scale")

        // Finite weights whose sum overflows still give a scale.
        let huge = Double.greatestFiniteMagnitude
        result = try Self.assign([Self.sample(1.0, huge), Self.sample(2.0, huge), Self.sample(3.0, huge)])
        #expect(result.scale?.median == 2.0)
        #expect(result.validCoverageDistanceMeters == Double.infinity)
        #expect(result.validIntervalCount == 3)

        result = try Self.assign([Self.sample(5.0, 3.0), Self.sample(5.0, 1.0), Self.sample(5.0, 2.0)])
        scale = try #require(result.scale)
        #expect(scale.lowerBound == 5.0 && scale.median == 5.0 && scale.upperBound == 5.0, "equal values keep a scale")
    }

    /// An infinite weight counts as valid coverage but has no part in the
    /// quantiles. A weight of zero, of either sign, is not valid.
    @Test func testInfiniteAndZeroWeights() throws {
        let infinite = Double.infinity

        var result = try Self.assign([Self.sample(7.0, infinite)])
        #expect(result.scale == nil)
        #expect(result.validIntervalCount == 1)
        #expect(result.validCoverageDistanceMeters == infinite)
        #expect(result.assignments[0].bucketIndex == nil)

        result = try Self.assign([Self.sample(1.0, infinite), Self.sample(2.0, 1.0), Self.sample(3.0, 1.0)])
        let scale = try #require(result.scale)
        #expect(scale.lowerBound == 2.0 && scale.median == 2.0 && scale.upperBound == 3.0)
        #expect(result.validIntervalCount == 3)
        #expect(result.assignments[0].normalizedValue != nil, "a value with infinite weight still has a bucket")

        result = try Self.assign([Self.sample(4.0, -0.0), Self.sample(5.0, 1.0), Self.sample(6.0, 1.0)])
        #expect(result.validIntervalCount == 2)
        #expect(result.scale != nil)
    }

    @Test func testNormalizationAndBuckets() throws {
        let input = [
            Self.sample(-10.0, 1.0), Self.sample(0.0, 1.0), Self.sample(5.0, 1.0),
            Self.sample(10.0, 1.0), Self.sample(20.0, 1.0),
            Self.sample(Double.nan, 0.0),
            Self.sample(nil, 0.0)
        ]
        var result = try Self.assign(input, Policy(lower: 0.2, upper: 0.8))
        let scale = try #require(result.scale)
        #expect(scale.lowerBound == -10.0 && scale.upperBound == 10.0)
        let out = result.assignments
        #expect(out[0].normalizedValue == 0.0 && out[0].bucketIndex == 0)
        #expect(out[2].normalizedValue == 0.75 && out[2].bucketIndex == 5)
        #expect(out[3].normalizedValue == 1.0 && out[3].bucketIndex == 6)
        #expect(out[4].normalizedValue == 1.0 && out[4].bucketIndex == 6, "above the scale clamps")
        #expect(out[5].normalizedValue == 0.5 && out[5].bucketIndex == 3, "a NaN value takes the midpoint")
        #expect(out[6].normalizedValue == nil && out[6].bucketIndex == nil, "no value: no data")
        #expect(result.noDataIntervalCount == 1)

        result = try Self.assign(input, Policy(lower: 0.2, upper: 0.8, span: 21.0))
        #expect(result.scale == nil && result.noDataIntervalCount == input.count, "span below the minimum")
        #expect(try Self.assign(input, Policy(lower: 0.2, upper: 0.8, span: Double.nan)).scale != nil)
        #expect(try Self.assign(input, Policy(lower: 0.2, upper: 0.8, span: Double.infinity)).scale == nil)

        let equal = [Self.sample(4.0, 1.0), Self.sample(4.0, 2.0)]
        result = try Self.assign(equal, Policy(span: 1e-12))
        #expect(result.scale != nil, "an equal scale meets the tolerance exactly")
        #expect(result.assignments[0].normalizedValue == 0.5)
        #expect(try Self.assign(equal, Policy(span: 1.0000001e-12)).scale == nil)

        result = try Self.assign(equal, Policy(minimum: 0, buckets: 1))
        #expect(result.assignments[0].bucketIndex == 1, "a bucket count below two becomes two")
    }

    @Test func testTooFewValidIntervalsGiveNoScale() throws {
        let count = 32
        let input = (0..<count).map { Self.sample(Double($0), 1.0 + Double($0)) }
        let result = try Self.assign(input, Policy(minimum: count + 1))
        #expect(result.scale == nil)
        #expect(result.noDataIntervalCount == count)
        #expect(result.assignments.allSatisfy { $0.bucketIndex == nil && $0.normalizedValue == nil })
    }
}
