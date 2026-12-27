import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RoutePointSanitizerTests {

    @Test func testNormalizeSortsFiltersAndKeepsMonotonicSeries() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            point(start.addingTimeInterval(20), lat: 1.002, lon: 103.002, distance: 50, elapsed: 20),
            point(start.addingTimeInterval(10), lat: 1.001, lon: 103.001, distance: 100, elapsed: 10),
            point(start.addingTimeInterval(15), lat: 100, lon: 103.001, distance: 75, elapsed: 15)
        ]

        let normalized = try RouteQualityProcessor().process(points, distancePolicy: .useSuppliedDistancesWhenValid).routePoints

        #expect(normalized.count == 2)
        #expect(abs(normalized[0].elapsedSeconds - 0) <= 0.001)
        #expect(abs(normalized[1].elapsedSeconds - 10) <= 0.001)
        #expect(normalized[1].distanceFromStartMeters > normalized[0].distanceFromStartMeters)
    }

    @Test func testSuppliedDistancesAreRebasedWhenCompleteAndMonotonic() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            point(start, lat: 1.0, lon: 103.0, distance: 50, elapsed: 0),
            point(start.addingTimeInterval(10), lat: 1.001, lon: 103.001, distance: 150, elapsed: 10)
        ]

        let normalized = try RouteQualityProcessor().process(points, distancePolicy: .useSuppliedDistancesWhenValid).routePoints

        #expect(abs(normalized[0].distanceFromStartMeters - 0) <= 0.001)
        #expect(abs(normalized[1].distanceFromStartMeters - 100) <= 0.001)
    }

    @Test func testPerSegmentDistancePolicyKeepsValidSegmentsWhenAnotherIsMissingData() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            point(start, lat: 1.0, lon: 103.0, distance: 500, elapsed: 0, segment: 0),
            point(start.addingTimeInterval(10), lat: 1.0001, lon: 103.0001, distance: 1_500, elapsed: 10, segment: 0),
            point(start.addingTimeInterval(20), lat: 1.01, lon: 103.01, distance: .nan, elapsed: 20, segment: 1),
            point(start.addingTimeInterval(30), lat: 1.0101, lon: 103.0101, distance: .nan, elapsed: 30, segment: 1)
        ]

        let normalized = try RouteQualityProcessor().process(points, distancePolicy: .useSuppliedDistancesPerSegment).routePoints

        #expect(abs(normalized[0].distanceFromStartMeters - 0) <= 0.001)
        #expect(abs(normalized[1].distanceFromStartMeters - 1_000) <= 0.001)
        #expect(abs(normalized[2].distanceFromStartMeters - 1_000) <= 0.001)
        #expect(normalized[3].distanceFromStartMeters > 1_000)
    }

    @Test func testSplitCalculationInterpolatesUnevenSamples() {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            point(start, lat: 1.0, lon: 103.0, distance: 0, elapsed: 0),
            point(start.addingTimeInterval(90), lat: 1.001, lon: 103.001, distance: 300, elapsed: 90),
            point(start.addingTimeInterval(360), lat: 1.002, lon: 103.002, distance: 1_200, elapsed: 360)
        ]
        let workout = RunWorkout(routePoints: points)

        let splits = SplitCalculator.calculateSplits(from: workout)

        #expect(splits.count == 2)
        #expect(abs(splits[0].distanceMeters - 1_000) <= 0.001)
        #expect(abs(splits[0].elapsedSeconds - 300) <= 0.001)
        #expect(abs(splits[1].distanceMeters - 200) <= 0.001)
        #expect(abs(splits[1].elapsedSeconds - 60) <= 0.001)
    }

    @Test func testHeartRateSmoothingPreservesPointAlignment() {
        let start = Date()
        let points = [
            point(start, lat: 1, lon: 103, distance: 0, elapsed: 0, heartRate: 120),
            point(start, lat: 1.001, lon: 103, distance: 100, elapsed: 30, heartRate: nil),
            point(start, lat: 1.002, lon: 103, distance: 200, elapsed: 60, heartRate: 140)
        ]

        let smoothed = MetricSmoother.smoothHeartRate(from: points, windowSize: 3)

        #expect(smoothed.count == points.count)
        #expect(smoothed[0] != nil)
        #expect(smoothed[1] == nil)
        #expect(smoothed[2] != nil)
    }

    @Test func testNormalizeDropsInvalidRouteMetricsButPreservesSourceHeartRateAndCadence() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            RoutePoint(
                timestamp: start,
                latitude: 1,
                longitude: 103,
                altitudeMeters: -5,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                speedMetersPerSecond: -1,
                paceSecondsPerKilometer: -300,
                heartRateBPM: 500,
                cadence: -80,
                horizontalAccuracy: -3
            )
        ]

        let normalized = try RouteQualityProcessor().process(points).routePoints

        #expect(normalized.count == 1)
        #expect(normalized[0].altitudeMeters == -5)
        #expect(normalized[0].speedMetersPerSecond == nil)
        #expect(normalized[0].paceSecondsPerKilometer == nil)
        #expect(normalized[0].heartRateBPM == 500)
        #expect(normalized[0].cadence == -80)
        #expect(normalized[0].horizontalAccuracy == nil)
    }

    @Test func testNormalizeAllowsZeroOptionalMetrics() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let points = [
            RoutePoint(
                timestamp: start,
                latitude: 1,
                longitude: 103,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                speedMetersPerSecond: 0,
                cadence: 0,
                horizontalAccuracy: 0
            )
        ]

        let normalized = try RouteQualityProcessor().process(points).routePoints

        #expect(normalized[0].speedMetersPerSecond == 0)
        #expect(normalized[0].cadence == 0)
        #expect(normalized[0].horizontalAccuracy == 0)
    }

    @Test func testBiometricAvailabilityIgnoresPreservedInvalidSourceValues() {
        let invalid = RunWorkout(routePoints: [
            RoutePoint(
                timestamp: Date(),
                latitude: 1,
                longitude: 103,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                heartRateBPM: .infinity,
                cadence: -80
            )
        ])
        let valid = RunWorkout(routePoints: [
            RoutePoint(
                timestamp: Date(),
                latitude: 1,
                longitude: 103,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0,
                heartRateBPM: 140,
                cadence: 170
            )
        ])

        #expect(!invalid.hasHeartRateData)
        #expect(!invalid.hasCadenceData)
        #expect(valid.hasHeartRateData)
        #expect(valid.hasCadenceData)
    }

    @Test(.timeLimit(.minutes(1)))
    func testTimestampResolutionWithOneKnownValueIsLinearAtHundredThousandPoints() throws {
        let pointCount = 100_000
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var timestamps = Array<Date?>(repeating: nil, count: pointCount)
        timestamps[0] = start
        let resolved = try #require(RouteTimestampResolver.resolve(timestamps))

        #expect(resolved.count == pointCount)
        #expect(resolved[0] == start)
        #expect(resolved[pointCount - 1] == start.addingTimeInterval(Double(pointCount - 1)))
    }

    @Test func testARouteOfOnePointKeepsItsTime() {
        let start = Date(timeIntervalSince1970: 1_700_000_000.123)
        #expect(RouteTimestampResolver.resolve([start]) == [start])
        #expect(RouteTimestampResolver.resolve([nil, start]) == [start.addingTimeInterval(-1), start])
    }

    /// Known times keep their exact value, also with fractions of a second.
    @Test func testAGapInTheMiddleIsFilledEvenly() {
        let first = Date(timeIntervalSince1970: 1_700_000_000.123)
        let second = Date(timeIntervalSince1970: 1_700_000_008.123)
        let resolved = RouteTimestampResolver.resolve([nil, first, nil, nil, nil, second, nil])

        #expect(resolved == [
            first.addingTimeInterval(-1), first,
            first.addingTimeInterval(2), first.addingTimeInterval(4), first.addingTimeInterval(6),
            second, second.addingTimeInterval(1),
        ])
        #expect(RouteTimestampResolver.resolve([nil, nil]) == nil)
        #expect(RouteTimestampResolver.resolve([]) == nil)
    }

    private func point(
        _ timestamp: Date,
        lat: Double,
        lon: Double,
        distance: Double,
        elapsed: Double,
        heartRate: Double? = nil,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: timestamp,
            latitude: lat,
            longitude: lon,
            distanceFromStartMeters: distance,
            elapsedSeconds: elapsed,
            heartRateBPM: heartRate,
            routeSegmentIndex: segment
        )
    }
}
