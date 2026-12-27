import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite struct RouteQualityProcessorTests {
    private let processor = RouteQualityProcessor()

    @Test func testCleanStraightRouteRemainsUnchanged() throws {
        let points = (0..<6).map { index in
            point(northMeters: Double(index) * 20, time: Double(index) * 10)
        }

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.id) == points.map(\.id))
        #expect(result.routePoints.map(\.latitude) == points.map(\.latitude))
        #expect(result.routePoints.map(\.longitude) == points.map(\.longitude))
        #expect(result.diagnostics == .empty)
        #expect(result.distanceSource == .coordinateDerived)
        #expect(result.distanceProvenance.segmentSources == [.coordinateDerived])
    }

    @Test func testIsolatedTeleportIsRemovedWithoutAccuracyData() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 1_000, time: 10),
            point(northMeters: 20, time: 20)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.id) == [points[0].id, points[2].id])
        #expect(result.diagnostics.discardedCoordinatePointCount == 1)
        #expect(result.analysisWarnings.contains(.coordinateOutliersRemoved))
    }

    @Test func testPoorAccuracyHalvesTheExcessDistanceASpikeNeeds() throws {
        // The detour is 80 m out and 70 m back around a 10 m bridge: an excess
        // of 140 m. That is below the 200 m a spike needs and above the 100 m
        // it needs when its accuracy is poor (250 m, above the useful 100 m)
        // and both neighbours are accurate. Both legs are faster than 12 m/s.
        func detour(spikeAccuracy: Double?) -> [RoutePoint] {
            let neighbourAccuracy: Double? = spikeAccuracy == nil ? nil : 5
            return [
                point(northMeters: 0, time: 0, horizontalAccuracy: neighbourAccuracy),
                point(northMeters: 80, time: 5, horizontalAccuracy: spikeAccuracy),
                point(northMeters: 10, time: 10, horizontalAccuracy: neighbourAccuracy)
            ]
        }
        let unknownAccuracy = detour(spikeAccuracy: nil)
        let poorAccuracy = detour(spikeAccuracy: 250)

        let kept = try processor.process(unknownAccuracy, sortByTimestamp: false)
        let removed = try processor.process(poorAccuracy, sortByTimestamp: false)

        #expect(kept.routePoints.map(\.id) == unknownAccuracy.map(\.id))
        #expect(kept.diagnostics.discardedCoordinatePointCount == 0)
        #expect(removed.routePoints.map(\.id) == [poorAccuracy[0].id, poorAccuracy[2].id])
        #expect(removed.diagnostics.discardedCoordinatePointCount == 1)
    }

    @Test func testInternallyCoherentHighSpeedSamplesRemain() throws {
        // Every step is 13 m/s, above the outlier-evidence threshold. The direct
        // bridge is equally fast, so no individual point is an isolated spike.
        let points = (0..<4).map { index in
            point(northMeters: Double(index) * 130, time: Double(index) * 10)
        }

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.id) == points.map(\.id))
        #expect(result.diagnostics.discardedCoordinatePointCount == 0)
        #expect(result.diagnostics.inferredRouteGapCount == 0)
    }

    @Test func testSustainedRelocatedClusterIntroducesOneCompactBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 520, time: 20),
            point(northMeters: 540, time: 30),
            point(northMeters: 560, time: 40)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.id) == points.map(\.id))
        #expect(result.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1, 1])
        #expect(result.diagnostics.inferredRouteGapCount == 1)
        #expect(result.analysisWarnings.contains(.implicitRouteGapIntroduced))
        #expect(abs(result.routePoints[2].distanceFromStartMeters - result.routePoints[1].distanceFromStartMeters) <= 0.5)
        #expect(abs((result.routePoints.last?.distanceFromStartMeters ?? -1) - 60) <= 1)
        #expect(result.distanceSource == .coordinateDerived)
    }

    @Test func testLongTimestampGapWithoutGeographicJumpDoesNotCreateBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 25, time: 310),
            point(northMeters: 30, time: 320)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(Set(result.routePoints.map(\.routeSegmentIndex)) == [0])
        #expect(result.diagnostics.inferredRouteGapCount == 0)
    }

    @Test func testExplicitRouteSegmentBoundaryIsPreservedWithoutDuplicateInference() throws {
        let points = [
            point(northMeters: 0, time: 0, segment: 0),
            point(northMeters: 20, time: 10, segment: 0),
            point(northMeters: 1_000, time: 20, segment: 1),
            point(northMeters: 1_020, time: 30, segment: 1),
            point(northMeters: 1_040, time: 40, segment: 1)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1, 1])
        #expect(result.diagnostics.inferredRouteGapCount == 0)
    }

    @Test func testFirstAndLastAnomaliesAreRetainedConservatively() throws {
        let leading = [
            point(northMeters: 1_000, time: 0),
            point(northMeters: 0, time: 10),
            point(northMeters: 20, time: 20),
            point(northMeters: 40, time: 30)
        ]
        let trailing = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 40, time: 20),
            point(northMeters: 1_000, time: 30)
        ]

        let leadingResult = try processor.process(leading, sortByTimestamp: false)
        let trailingResult = try processor.process(trailing, sortByTimestamp: false)

        #expect(leadingResult.routePoints.map(\.id) == leading.map(\.id))
        #expect(trailingResult.routePoints.map(\.id) == trailing.map(\.id))
        #expect(leadingResult.diagnostics.discardedCoordinatePointCount == 0)
        #expect(trailingResult.diagnostics.discardedCoordinatePointCount == 0)
    }

    @Test func testSparseCadenceRelocatedClusterStillCreatesBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 520, time: 300),
            point(northMeters: 820, time: 360),
            point(northMeters: 1_120, time: 420)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1, 1])
        #expect(result.diagnostics.inferredRouteGapCount == 1)
        #expect(
            abs(result.routePoints[2].distanceFromStartMeters - result.routePoints[1].distanceFromStartMeters) <= 0.5
        )
    }

    @Test func testUniformSparseCadenceDoesNotCreateFalseBoundaries() throws {
        let points = (0..<6).map { index in
            point(
                northMeters: Double(index) * 500,
                time: Double(index) * 300
            )
        }

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(Set(result.routePoints.map(\.routeSegmentIndex)) == [0])
        #expect(result.diagnostics.inferredRouteGapCount == 0)
    }

    @Test func testInferredGapPreservesMixedDistanceProvenanceBySourceSegment() throws {
        let points = [
            point(northMeters: 0, time: 0, suppliedDistance: 0, segment: 0),
            point(northMeters: 20, time: 10, suppliedDistance: 20, segment: 0),
            point(northMeters: 520, time: 20, suppliedDistance: 520, segment: 0),
            point(northMeters: 540, time: 30, suppliedDistance: 540, segment: 0),
            point(northMeters: 560, time: 40, suppliedDistance: 560, segment: 0),
            point(northMeters: 2_000, time: 50, suppliedDistance: 1_000, segment: 1),
            point(northMeters: 2_020, time: 60, suppliedDistance: 1_100, segment: 1)
        ]

        let result = try processor.process(
            points,
            distancePolicy: .useSuppliedDistancesForSegments([1]),
            sortByTimestamp: false
        )

        #expect(result.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1, 1, 2, 2])
        #expect(result.distanceSource == .mixed)
        #expect(
            result.distanceProvenance.segmentSources == [.coordinateDerived, .coordinateDerived, .deviceSupplied]
        )
        #expect(abs((result.routePoints.last?.distanceFromStartMeters ?? -1) - 160) <= 2)
    }

    @Test func testSuppliedDistanceSurvivesCoordinateCleanupWhileComputedDistanceExcludesSpike() throws {
        let points = [
            point(northMeters: 0, time: 0, suppliedDistance: 100),
            point(northMeters: 1_000, time: 10, suppliedDistance: 200),
            point(northMeters: 20, time: 20, suppliedDistance: 300)
        ]

        let supplied = try processor.process(
            points,
            distancePolicy: .useSuppliedDistancesWhenValid,
            sortByTimestamp: false
        )
        let computed = try processor.process(
            points,
            distancePolicy: .computeFromCoordinates,
            sortByTimestamp: false
        )

        #expect(supplied.routePoints.map(\.id) == [points[0].id, points[2].id])
        #expect(abs((supplied.routePoints.last?.distanceFromStartMeters ?? -1) - 200) <= 0.001)
        #expect(supplied.distanceSource == .deviceSupplied)

        #expect(computed.routePoints.map(\.id) == [points[0].id, points[2].id])
        #expect(abs((computed.routePoints.last?.distanceFromStartMeters ?? -1) - 20) <= 1)
        #expect(computed.distanceSource == .coordinateDerived)
    }

    @Test func testImpossibleSourceSpeedAndItsPaceAreRejectedButLegitimateSprintIsPreserved() throws {
        let points = [
            point(
                northMeters: 0,
                time: 0,
                speedMetersPerSecond: 25,
                paceSecondsPerKilometer: 40
            ),
            point(
                northMeters: 140,
                time: 10,
                speedMetersPerSecond: 14,
                paceSecondsPerKilometer: 1_000 / 14
            )
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints[0].speedMetersPerSecond == nil)
        #expect(result.routePoints[0].paceSecondsPerKilometer == nil)
        #expect(abs((result.routePoints[1].speedMetersPerSecond ?? -1) - 14) <= 0.001)
        #expect(result.diagnostics.invalidSourceSpeedSampleCount == 1)
    }

    @Test func testStaleZeroSourceSpeedIsReplacedByDerivedMovementSpeed() throws {
        var workout = RunWorkout(routePoints: [
            point(northMeters: 0, time: 0),
            point(northMeters: 30, time: 10, speedMetersPerSecond: 0)
        ])

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .computeFromCoordinates
        )

        #expect(abs((workout.routePoints[1].speedMetersPerSecond ?? -1) - 3) <= 0.05)
        #expect(
            abs((workout.routePoints[1].paceSecondsPerKilometer ?? -1) - (1_000 / 3)) <= 5
        )
        #expect(workout.qualityDiagnostics.invalidSourceSpeedSampleCount == 1)
    }

    @Test func testPositiveSourceSpeedOnStationaryIntervalIsDiscarded() throws {
        let result = try RouteQualityProcessor().process([
            point(northMeters: 0, time: 0),
            point(northMeters: 0, time: 10, speedMetersPerSecond: 3)
        ])

        #expect(result.routePoints[1].speedMetersPerSecond == nil)
        #expect(result.routePoints[1].paceSecondsPerKilometer == nil)
        #expect(result.diagnostics.invalidSourceSpeedSampleCount == 1)
    }

    /// The pace of a speed this small overflows to infinity, which JSON
    /// cannot hold, so the point has no pace and the workout still encodes.
    @Test func testTinySourceSpeedOnStationaryIntervalHasNoPaceAndEncodes() throws {
        var workout = RunWorkout(routePoints: [
            point(northMeters: 0, time: 0),
            point(northMeters: 0, time: 10, speedMetersPerSecond: 1e-310)
        ])

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .computeFromCoordinates
        )

        #expect(workout.routePoints[1].speedMetersPerSecond == 1e-310)
        #expect(workout.routePoints[1].paceSecondsPerKilometer == nil)
        #expect(throws: Never.self) { try JSONEncoder().encode(workout) }
    }

    @Test func testImpossibleDerivedSpeedFromSuppliedDistanceRemainsUnavailable() throws {
        var workout = RunWorkout(routePoints: [
            point(northMeters: 0, time: 0, suppliedDistance: 0),
            point(northMeters: 10, time: 1, suppliedDistance: 1_000)
        ])

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .useSuppliedDistancesWhenValid
        )

        #expect(workout.routePoints[1].speedMetersPerSecond == nil)
        #expect(workout.routePoints[1].paceSecondsPerKilometer == nil)
        #expect(workout.summary.averageSpeedMetersPerSecond == 0)
        #expect(workout.summary.averagePaceSecondsPerKilometer == 0)
    }

    @Test func testHeartRateAndCadenceRemainSourceValues() throws {
        var first = point(northMeters: 0, time: 0)
        first.heartRateBPM = .infinity
        first.cadence = -12
        var second = point(northMeters: 20, time: 10)
        second.heartRateBPM = 500
        second.cadence = 0

        let result = try processor.process([first, second], sortByTimestamp: false)

        #expect(result.routePoints[0].heartRateBPM == .infinity)
        #expect(result.routePoints[0].cadence == -12)
        #expect(result.routePoints[1].heartRateBPM == 500)
        #expect(result.routePoints[1].cadence == 0)
    }

    @Test func testMalformedCoordinatesAndAltitudesDoNotTrap() throws {
        var invalidCoordinate = point(northMeters: 0, time: 0)
        invalidCoordinate.latitude = .nan
        var nonFiniteAltitude = point(northMeters: 10, time: 10)
        nonFiniteAltitude.altitudeMeters = .infinity
        var outOfRangeAltitude = point(northMeters: 20, time: 20)
        outOfRangeAltitude.altitudeMeters = 20_000

        let result = try processor.process(
            [invalidCoordinate, nonFiniteAltitude, outOfRangeAltitude],
            sortByTimestamp: false
        )

        #expect(result.routePoints.count == 2)
        #expect(result.routePoints[0].altitudeMeters == nil)
        #expect(result.routePoints[1].altitudeMeters == 20_000)
        #expect(result.diagnostics.invalidCoordinatePointCount == 1)
        #expect(result.diagnostics.discardedAltitudeSampleCount == 2)
        #expect(result.analysisWarnings.contains(.insufficientReliableElevation))
    }

    @Test func testCancellationPropagatesAsCancellationError() {
        let policy = RouteQualityPolicy(cancellationCheckStride: 1)
        let processor = RouteQualityProcessor(policy: policy)
        let points = (0..<10).map { index in
            point(northMeters: Double(index) * 10, time: Double(index))
        }

        let error = #expect(throws: (any Error).self) {
            try processor.process(points, sortByTimestamp: false, isCancelled: { true })
        }
        if let error {
            #expect(error is CancellationError)
        }
    }

    @Test func testCancellationAfterCoordinateProcessingHasBegunStillPropagates() {
        let policy = RouteQualityPolicy(cancellationCheckStride: 100)
        let processor = RouteQualityProcessor(policy: policy)
        let probe = CancellationProbe(cancelAfterCheckCount: 650)
        let points = (0..<20_000).map { index in
            point(northMeters: Double(index) * 2, time: Double(index))
        }

        let error = #expect(throws: (any Error).self) {
            try processor.process(
                points,
                sortByTimestamp: false,
                isCancelled: probe.shouldCancel
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(probe.checkCount > 650)
    }

    @Test func testCancellationDuringKernelCallTakesPrecedenceOverKernelError() {
        let processor = RouteQualityProcessor(
            policy: RouteQualityPolicy(maximumPlausibleRunningSpeedMetersPerSecond: .infinity)
        )
        let points = (0..<3).map { point(northMeters: Double($0) * 10, time: Double($0)) }

        #expect(throws: RouteQualityError.invalidPolicy) {
            try processor.processGeometry(points, distancePolicy: .computeFromCoordinates, isCancelled: { false })
        }
        // The check before the kernel call passes; the next one is cancelled.
        let probe = CancellationProbe(cancelAfterCheckCount: 1)
        #expect(throws: CancellationError.self) {
            try processor.processGeometry(
                points, distancePolicy: .computeFromCoordinates, isCancelled: probe.shouldCancel
            )
        }
    }

    @Test func testCancellationAfterQualityPassLeavesWorkoutUnchanged() throws {
        let policy = RouteQualityPolicy(cancellationCheckStride: 1)
        let points = (0..<100).map { index in
            point(northMeters: Double(index) * 2, time: Double(index))
        }
        let qualityProbe = CancellationProbe(cancelAfterCheckCount: .max)
        _ = try RouteQualityProcessor(policy: policy).process(
            points,
            sortByTimestamp: false,
            isCancelled: qualityProbe.shouldCancel
        )

        var workout = RunWorkout(routePoints: points)
        let original = workout
        let analysisProbe = CancellationProbe(
            cancelAfterCheckCount: qualityProbe.checkCount
        )

        let error = #expect(throws: (any Error).self) {
            try WorkoutAnalyzer().normalizeAndAnalyze(
                &workout,
                distancePolicy: .computeFromCoordinates,
                policy: policy,
                isCancelled: analysisProbe.shouldCancel
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(workout == original)
    }

    @Test(.timeLimit(.minutes(1)))
    func testHundredThousandPointRouteCompletesWithinLinearTimeBudget() throws {
        let pointCount = 100_000
        var points: [RoutePoint] = []
        points.reserveCapacity(pointCount)
        for index in 0..<pointCount {
            points.append(point(
                northMeters: Double(index) * 10,
                time: Double(index),
                suppliedDistance: Double(index) * 10
            ))
        }

        let result = try processor.process(points, sortByTimestamp: false)

        #expect(result.routePoints.count == pointCount)
        let expectedDistance = GeoDistance.distanceMeters(
            fromLat: points[0].latitude,
            lon: points[0].longitude,
            toLat: points[pointCount - 1].latitude,
            lon: points[pointCount - 1].longitude
        )
        // A sum over the 99,999 steps between 100,000 points against one
        // computation of the whole distance; the 25 m tolerance is small
        // against 1,000 km.
        #expect(
            abs((result.routePoints.last?.distanceFromStartMeters ?? -1) - expectedDistance) <= 25
        )
    }

    @Test func testDuplicateCoordinatesProduceZeroStepDistance() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 0, time: 10),
            point(northMeters: 25, time: 20),
        ]
        let result = try processor.process(
            points,
            distancePolicy: .computeFromCoordinates,
            sortByTimestamp: false
        )

        #expect(abs(result.routePoints[1].distanceFromStartMeters - 0) <= 1e-9)
        // A second call for the same pair can differ: Core Location reuses a
        // scale from the call before it.
        #expect(GeoDistance.isWithinPreviousCallTolerance(
            result.routePoints[2].distanceFromStartMeters,
            of: GeoDistance.distanceMeters(
                fromLat: points[1].latitude,
                lon: points[1].longitude,
                toLat: points[2].latitude,
                lon: points[2].longitude
            )
        ))
    }

    /// When full processing fails, the uncancellable fallback keeps the
    /// retained points' distances consistent with its coordinate-derived
    /// source: recompute from the same Core Location distance and keep the
    /// cumulative value across segment boundaries.
    @Test func testUncancellableFallbackRecomputesCoordinateDistances() {
        var points = [
            point(northMeters: 0, time: 0, suppliedDistance: 900),
            point(northMeters: 30, time: 10, suppliedDistance: 400),
            point(northMeters: 75, time: 20, suppliedDistance: 4, segment: 1),
            point(northMeters: 110, time: 30, suppliedDistance: 12, segment: 1)
        ]
        // A non-finite timestamp makes the full processing path throw, so
        // processUncancellable has to use its fallback.
        points[1].timestamp = Date(timeIntervalSince1970: .nan)
        #expect(throws: (any Error).self) {
            try processor.process(points, sortByTimestamp: false)
        }

        let result = processor.processUncancellable(points, sortByTimestamp: false)
        let firstStep = GeoDistance.distanceMeters(
            fromLat: points[0].latitude, lon: points[0].longitude,
            toLat: points[1].latitude, lon: points[1].longitude
        )
        let secondStep = GeoDistance.distanceMeters(
            fromLat: points[2].latitude, lon: points[2].longitude,
            toLat: points[3].latitude, lon: points[3].longitude
        )

        #expect(result.distanceSource == .coordinateDerived)
        #expect(result.routePoints.map(\.id) == points.map(\.id))
        #expect(abs(result.routePoints[0].distanceFromStartMeters - 0) <= 1e-6)
        // The fallback's calls and the two above can differ: Core Location
        // reuses a scale from the call before each one.
        #expect(GeoDistance.isWithinPreviousCallTolerance(result.routePoints[1].distanceFromStartMeters, of: firstStep))
        #expect(GeoDistance.isWithinPreviousCallTolerance(result.routePoints[2].distanceFromStartMeters, of: firstStep))
        #expect(GeoDistance.isWithinPreviousCallTolerance(
            result.routePoints[3].distanceFromStartMeters, of: firstStep + secondStep
        ))
    }

    /// Points that share one timestamp and carry a negative elapsed time, as
    /// a JSON workout can supply them, give neither source of elapsed time.
    /// The elapsed time is then each point's position.
    @Test func testElapsedTimeFallsBackToThePointIndex() throws {
        var points = (0..<4).map { index in
            point(northMeters: Double(index) * 3, time: 0)
        }
        for (index, elapsed) in [-30.0, -20, -10, 0].enumerated() {
            points[index].elapsedSeconds = elapsed
        }

        let result = try processor.process(points)

        #expect(result.routePoints.map(\.id) == points.map(\.id))
        #expect(result.routePoints.map(\.elapsedSeconds) == [0, 1, 2, 3])
    }

    private func point(
        northMeters: Double,
        time: Double,
        suppliedDistance: Double = 0,
        altitudeMeters: Double? = nil,
        speedMetersPerSecond: Double? = nil,
        paceSecondsPerKilometer: Double? = nil,
        horizontalAccuracy: Double? = nil,
        segment: Int = 0,
        id: UUID = UUID()
    ) -> RoutePoint {
        let originLatitude = 1.0
        let originLongitude = 103.0
        let latitude = originLatitude + northMeters / 111_132
        return RoutePoint(
            id: id,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + time),
            latitude: latitude,
            longitude: originLongitude,
            altitudeMeters: altitudeMeters,
            distanceFromStartMeters: suppliedDistance,
            elapsedSeconds: time,
            speedMetersPerSecond: speedMetersPerSecond,
            paceSecondsPerKilometer: paceSecondsPerKilometer,
            horizontalAccuracy: horizontalAccuracy,
            routeSegmentIndex: segment
        )
    }

    private final class CancellationProbe: Sendable {
        private let cancelAfterCheckCount: Int
        private let checks = Mutex(0)

        init(cancelAfterCheckCount: Int) {
            self.cancelAfterCheckCount = cancelAfterCheckCount
        }

        var checkCount: Int {
            checks.withLock { $0 }
        }

        func shouldCancel() -> Bool {
            checks.withLock {
                $0 += 1
                return $0 > cancelAfterCheckCount
            }
        }
    }
}
