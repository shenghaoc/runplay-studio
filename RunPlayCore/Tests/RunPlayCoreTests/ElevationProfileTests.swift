import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ElevationProfileTests {
    @Test func testFlatJitterDoesNotAccumulateMaterialGainOrLoss() throws {
        let jitter = [-1.0, 0, 1, 0]
        let points = (0...100).map { index in
            elevationPoint(
                distance: Double(index) * 10,
                altitude: 100 + jitter[index % jitter.count]
            )
        }

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.hasMeaningfulElevation)
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 1)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 1)
    }

    @Test func testGradualHundredMeterClimbRemainsApproximatelyHundredMeters() throws {
        let points = (0...100).map { index in
            let fraction = Double(index) / 100
            return elevationPoint(distance: fraction * 1_000, altitude: fraction * 100)
        }

        let profile = ElevationProfile(routePoints: points)

        #expect(try abs(#require(profile.totalAscentMeters) - 100) <= 3)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 1)
        #expect(try abs(#require(profile.signedChange(from: 0, to: 1_000)) - 100) <= 3)
        // Between two samples: the altitude is interpolated inside one run (50 m at 500 m, 51 m at 510 m).
        #expect(try abs(#require(profile.correctedAltitude(atDistance: 505)) - 50.5) <= 0.001)
    }

    @Test func testBelowSeaLevelElevationSupportsGainAndLoss() throws {
        let points = [
            elevationPoint(distance: 0, altitude: -50),
            elevationPoint(distance: 500, altitude: -20),
            elevationPoint(distance: 1_000, altitude: -40)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(try abs(#require(profile.totalAscentMeters) - 30) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 20) <= 0.001)
        #expect(profile.correctedAltitude(atPointIndex: 0) == -50)
    }

    @Test func testIsolatedAltitudeSpikeIsRejectedWithoutMutatingSourceAltitude() throws {
        let points = [
            elevationPoint(distance: 0, altitude: 100),
            elevationPoint(distance: 25, altitude: 100),
            elevationPoint(distance: 50, altitude: 500),
            elevationPoint(distance: 75, altitude: 100),
            elevationPoint(distance: 100, altitude: 100)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 2))
        #expect(
            try abs(#require(profile.correctedAltitude(atPointIndex: 2)) - 100) <= 0.001
        )
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 0.5)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 0.5)
    }

    @Test func testExtremeTwoSampleAltitudeExcursionIsRejected() throws {
        let points = [100.0, 100, 500, 500, 100, 100].enumerated().map { index, altitude in
            elevationPoint(distance: Double(index) * 20, altitude: altitude)
        }

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 2))
        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 3))
        #expect(profile.correctedAltitude(atPointIndex: 2) == nil)
        #expect(profile.correctedAltitude(atPointIndex: 3) == nil)
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 0.5)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 0.5)
    }

    @Test func testSustainedEndpointClimbIsNotRejected() throws {
        let points = [100.0, 140, 180, 220].enumerated().map { index, altitude in
            elevationPoint(distance: Double(index) * 25, altitude: altitude)
        }

        let profile = ElevationProfile(routePoints: points)

        #expect(!(profile.samples.contains { $0.sourceAltitudeWasRejected }))
        #expect(try abs(#require(profile.totalAscentMeters) - 120) <= 0.001)
    }

    @Test func testExtremeSpikeAtSegmentStartIsRejected() throws {
        let points = [
            elevationPoint(distance: 0, altitude: 100, segment: 0),
            elevationPoint(distance: 25, altitude: 100, segment: 0),
            elevationPoint(distance: 50, altitude: 100, segment: 0),
            elevationPoint(distance: 50, altitude: 500, segment: 1),
            elevationPoint(distance: 75, altitude: 100, segment: 1),
            elevationPoint(distance: 100, altitude: 100, segment: 1)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 3))
        #expect(profile.correctedAltitude(atPointIndex: 3) == nil)
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 0.001)
    }

    @Test func testExtremeSpikeAfterMissingAltitudeGapIsRejected() throws {
        let points = [
            elevationPoint(distance: 0, altitude: 100),
            elevationPoint(distance: 25, altitude: 100),
            elevationPoint(distance: 50, altitude: nil),
            elevationPoint(distance: 75, altitude: 500),
            elevationPoint(distance: 100, altitude: 100),
            elevationPoint(distance: 125, altitude: 100)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 3))
        #expect(profile.correctedAltitude(atPointIndex: 3) == nil)
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 0.001)
    }

    @Test func testRejectedEndpointsDoNotBecomeBaselinesForInteriorRejection() throws {
        let points = [500.0, 100, 100, 500].enumerated().map { index, altitude in
            elevationPoint(distance: Double(index) * 25, altitude: altitude)
        }

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 0))
        #expect(!profile.sourceAltitudeWasRejected(atPointIndex: 1))
        #expect(!profile.sourceAltitudeWasRejected(atPointIndex: 2))
        #expect(profile.sourceAltitudeWasRejected(atPointIndex: 3))
        // A rejected endpoint has one neighbour only, so it is never filled.
        #expect(profile.correctedAltitude(atPointIndex: 0) == nil)
        #expect(profile.correctedAltitude(atPointIndex: 3) == nil)
        #expect(profile.correctedAltitude(atPointIndex: 1) == 100)
        #expect(profile.correctedAltitude(atPointIndex: 2) == 100)
        #expect(try abs(#require(profile.totalAscentMeters) - 0) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 0) <= 0.001)
    }

    @Test func testSwitchbackHillUsesTraveledSpanInsteadOfEndpointChord() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, altitudeMeters: 100, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(60), latitude: 1.0015, longitude: 103.0015, altitudeMeters: 140, distanceFromStartMeters: 165, elapsedSeconds: 60),
            RoutePoint(timestamp: start.addingTimeInterval(120), latitude: 1.0009, longitude: 103, altitudeMeters: 100, distanceFromStartMeters: 330, elapsedSeconds: 120)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(!profile.sourceAltitudeWasRejected(atPointIndex: 1))
        #expect(try abs(#require(profile.totalAscentMeters) - 40) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 40) <= 0.001)
    }

    @Test func testCustomMinimumElevationHighlightWindowIsHonored() throws {
        let points = (0...4).map { index in
            elevationPoint(distance: Double(index) * 20, altitude: Double(index) * 10)
        }
        let workout = RunWorkout(routePoints: points)
        let policy = RouteQualityPolicy(
            elevationHighlightWindowRouteFraction: 1,
            elevationHighlightMinimumWindowMeters: 50,
            elevationHighlightMaximumWindowMeters: 50,
            elevationHighlightMinimumStepMeters: 10,
            elevationHighlightStepsPerWindow: 5
        )
        let context = WorkoutAnalysisContext(workout: workout, policy: policy)

        let segments = try SegmentDetector.detectSegments(
            from: workout,
            context: context,
            policy: policy,
            isCancelled: { false }
        )

        #expect(segments.first { $0.type == .biggestClimb } != nil)
    }

    @Test func testMissingAltitudeRemainsAGapAndIsNotInterpolated() throws {
        let policy = RouteQualityPolicy(elevationSmoothingRadiusMeters: 100)
        let points = [
            elevationPoint(distance: 0, altitude: 100),
            elevationPoint(distance: 10, altitude: 105),
            elevationPoint(distance: 20, altitude: nil),
            elevationPoint(distance: 30, altitude: 110),
            elevationPoint(distance: 40, altitude: 115)
        ]

        let profile = ElevationProfile(routePoints: points, policy: policy)

        #expect(profile.correctedAltitude(atPointIndex: 2) == nil)
        #expect(profile.correctedAltitude(atDistance: 20) == nil)
        #expect(!profile.hasContinuousReliableElevation(from: 0, to: 40))
        #expect(try abs(#require(profile.totalAscentMeters) - 10) <= 0.001)
    }

    @Test func testRouteSegmentsUseIndependentSmoothingAndGainLoss() throws {
        let policy = RouteQualityPolicy(elevationSmoothingRadiusMeters: 100)
        let points = [
            elevationPoint(distance: 0, altitude: 0, segment: 0),
            elevationPoint(distance: 50, altitude: 5, segment: 0),
            elevationPoint(distance: 100, altitude: 10, segment: 0),
            elevationPoint(distance: 100, altitude: 1_000, segment: 1),
            elevationPoint(distance: 150, altitude: 995, segment: 1),
            elevationPoint(distance: 200, altitude: 990, segment: 1)
        ]

        let profile = ElevationProfile(routePoints: points, policy: policy)

        #expect(try abs(#require(profile.totalAscentMeters) - 10) <= 0.001)
        #expect(try abs(#require(profile.totalDescentMeters) - 10) <= 0.001)
        #expect(!profile.hasContinuousReliableElevation(from: 0, to: 200))
        #expect(profile.correctedAltitude(atDistance: 100, boundary: .rangeEnd) == 10)
        #expect(profile.correctedAltitude(atDistance: 100, boundary: .rangeStart) == 1_000)
    }

    @Test func testSamplesKeepExactPointIdentityDistanceAndMissingGapAlignment() {
        let points = [
            elevationPoint(distance: 0, altitude: 10),
            elevationPoint(distance: 25, altitude: nil),
            elevationPoint(distance: 50, altitude: 20, segment: 1)
        ]

        let profile = ElevationProfile(routePoints: points)

        #expect(profile.samples.map(\.routePointID) == points.map(\.id))
        #expect(profile.samples.map(\.routeSegmentIndex) == [0, 0, 1])
        #expect(
            profile.samples.map(\.distanceFromStartMeters) == points.map(\.distanceFromStartMeters)
        )
        #expect(profile.samples[1].correctedAltitudeMeters == nil)
    }

    @Test func testDifferentSamplingFrequenciesProduceSimilarGainAndLoss() throws {
        let sparse = sampledHill(pointCount: 21)
        let dense = sampledHill(pointCount: 201)

        let sparseProfile = ElevationProfile(routePoints: sparse)
        let denseProfile = ElevationProfile(routePoints: dense)
        let sparseAscent = try #require(sparseProfile.totalAscentMeters)
        let denseAscent = try #require(denseProfile.totalAscentMeters)
        let sparseDescent = try #require(sparseProfile.totalDescentMeters)
        let denseDescent = try #require(denseProfile.totalDescentMeters)

        #expect(abs(sparseAscent - denseAscent) <= 3)
        #expect(abs(sparseDescent - denseDescent) <= 3)
    }

    @Test func testEmptySinglePointAndSparseShortRoutesUseSafeFallbacks() throws {
        let empty = ElevationProfile(routePoints: [])
        #expect(empty.samples.isEmpty)
        #expect(!empty.hasMeaningfulElevation)
        #expect(empty.totalAscentMeters == nil)
        #expect(empty.totalDescentMeters == nil)

        let single = ElevationProfile(routePoints: [elevationPoint(distance: 0, altitude: 12)])
        #expect(single.correctedAltitude(atPointIndex: 0) == 12)
        #expect(!single.hasMeaningfulElevation)
        #expect(single.totalAscentMeters == nil)

        let sparsePolicy = RouteQualityPolicy(minimumReliableAltitudeSampleCount: 3)
        let sparse = ElevationProfile(
            routePoints: [
                elevationPoint(distance: 0, altitude: 12),
                elevationPoint(distance: 10, altitude: 13)
            ],
            policy: sparsePolicy
        )
        #expect(sparse.samples.count == 2)
        #expect(sparse.correctedAltitude(atPointIndex: 1) == 13)
        #expect(!sparse.hasMeaningfulElevation)
        #expect(sparse.totalAscentMeters == nil)
    }

    @Test func testHundredThousandPointProfileCompletesWithinLinearTimeBudget() throws {
        let pointCount = 100_000
        var points: [RoutePoint] = []
        points.reserveCapacity(pointCount)
        for index in 0..<pointCount {
            points.append(elevationPoint(
                distance: Double(index) * 2,
                altitude: 100 + Double((index % 3) - 1)
            ))
        }

        let clock = ContinuousClock()
        let start = clock.now
        let profile = ElevationProfile(routePoints: points)
        let duration = start.duration(to: clock.now)

        #expect(profile.samples.count == pointCount)
        #expect(profile.hasMeaningfulElevation)
        #expect(duration < .seconds(20), "100,000-point elevation profile took \(duration)")
    }

    @Test func testCancellationAfterElevationProcessingHasBegunStillPropagates() {
        let policy = RouteQualityPolicy(cancellationCheckStride: 100)
        let probe = CancellationProbe(cancelAfterCheckCount: 250)
        let points = (0..<20_000).map { index in
            elevationPoint(
                distance: Double(index) * 2,
                altitude: 100 + Double(index % 4)
            )
        }

        let error = #expect(throws: (any Error).self) {
            try ElevationProfile.build(
                routePoints: points,
                policy: policy,
                isCancelled: probe.shouldCancel
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(probe.checkCount > 250)
    }

    @Test func testOutOfRangeAltitudeIsUnavailableWithoutMutatingSource() throws {
        let points = [
            elevationPoint(distance: 0, altitude: 20_000),
            elevationPoint(distance: 20, altitude: 20_001)
        ]

        let built = try ElevationProfile.build(
            routePoints: points,
            policy: .runningDefault,
            isCancelled: { false }
        )

        #expect(!built.profile.hasMeaningfulElevation)
        #expect(built.profile.correctedAltitude(atPointIndex: 0) == nil)
        #expect(built.profile.correctedAltitude(atPointIndex: 1) == nil)
        #expect(built.rejectedAltitudeCount == 2)
    }

    private func sampledHill(pointCount: Int) -> [RoutePoint] {
        (0..<pointCount).map { index in
            let fraction = Double(index) / Double(pointCount - 1)
            let distance = fraction * 1_000
            let altitude = 50 + 20 * sin(fraction * 2 * .pi)
            return elevationPoint(distance: distance, altitude: altitude)
        }
    }

    private func elevationPoint(
        distance: Double,
        altitude: Double?,
        segment: Int = 0,
        id: UUID = UUID()
    ) -> RoutePoint {
        RoutePoint(
            id: id,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + distance),
            latitude: 1 + distance / 111_132,
            longitude: 103,
            altitudeMeters: altitude,
            distanceFromStartMeters: distance,
            elapsedSeconds: distance,
            routeSegmentIndex: segment
        )
    }

    private final class CancellationProbe: @unchecked Sendable {
        private let lock = NSLock()
        private let cancelAfterCheckCount: Int
        private var checks = 0

        init(cancelAfterCheckCount: Int) {
            self.cancelAfterCheckCount = cancelAfterCheckCount
        }

        var checkCount: Int {
            lock.withLock { checks }
        }

        func shouldCancel() -> Bool {
            lock.withLock {
                checks += 1
                return checks > cancelAfterCheckCount
            }
        }
    }
}
