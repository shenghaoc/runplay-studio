import Foundation
import XCTest
@testable import RunPlayCore

final class RouteQualityProcessorTests: XCTestCase {
    private let processor = RouteQualityProcessor()

    func testCleanStraightRouteRemainsUnchanged() throws {
        let points = (0..<6).map { index in
            point(northMeters: Double(index) * 20, time: Double(index) * 10)
        }

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.id), points.map(\.id))
        XCTAssertEqual(result.routePoints.map(\.latitude), points.map(\.latitude))
        XCTAssertEqual(result.routePoints.map(\.longitude), points.map(\.longitude))
        XCTAssertEqual(result.diagnostics, .empty)
        XCTAssertEqual(result.distanceSource, .coordinateDerived)
        XCTAssertEqual(result.distanceProvenance.segmentSources, [.coordinateDerived])
    }

    func testIsolatedTeleportIsRemovedWithoutAccuracyData() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 1_000, time: 10),
            point(northMeters: 20, time: 20)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.id), [points[0].id, points[2].id])
        XCTAssertEqual(result.diagnostics.discardedCoordinatePointCount, 1)
        XCTAssertTrue(result.analysisWarnings.contains(.coordinateOutliersRemoved))
    }

    func testPoorAccuracyHalvesTheExcessDistanceASpikeNeeds() throws {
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

        XCTAssertEqual(kept.routePoints.map(\.id), unknownAccuracy.map(\.id))
        XCTAssertEqual(kept.diagnostics.discardedCoordinatePointCount, 0)
        XCTAssertEqual(removed.routePoints.map(\.id), [poorAccuracy[0].id, poorAccuracy[2].id])
        XCTAssertEqual(removed.diagnostics.discardedCoordinatePointCount, 1)
    }

    func testInternallyCoherentHighSpeedSamplesRemain() throws {
        // Every step is 13 m/s, above the outlier-evidence threshold. The direct
        // bridge is equally fast, so no individual point is an isolated spike.
        let points = (0..<4).map { index in
            point(northMeters: Double(index) * 130, time: Double(index) * 10)
        }

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.id), points.map(\.id))
        XCTAssertEqual(result.diagnostics.discardedCoordinatePointCount, 0)
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 0)
    }

    func testSustainedRelocatedClusterIntroducesOneCompactBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 520, time: 20),
            point(northMeters: 540, time: 30),
            point(northMeters: 560, time: 40)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.id), points.map(\.id))
        XCTAssertEqual(result.routePoints.map(\.routeSegmentIndex), [0, 0, 1, 1, 1])
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 1)
        XCTAssertTrue(result.analysisWarnings.contains(.implicitRouteGapIntroduced))
        XCTAssertEqual(result.routePoints[2].distanceFromStartMeters, result.routePoints[1].distanceFromStartMeters, accuracy: 0.5)
        XCTAssertEqual(result.routePoints.last?.distanceFromStartMeters ?? -1, 60, accuracy: 1)
        XCTAssertEqual(result.distanceSource, .coordinateDerived)
    }

    func testLongTimestampGapWithoutGeographicJumpDoesNotCreateBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 25, time: 310),
            point(northMeters: 30, time: 320)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(Set(result.routePoints.map(\.routeSegmentIndex)), [0])
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 0)
    }

    func testExplicitRouteSegmentBoundaryIsPreservedWithoutDuplicateInference() throws {
        let points = [
            point(northMeters: 0, time: 0, segment: 0),
            point(northMeters: 20, time: 10, segment: 0),
            point(northMeters: 1_000, time: 20, segment: 1),
            point(northMeters: 1_020, time: 30, segment: 1),
            point(northMeters: 1_040, time: 40, segment: 1)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.routeSegmentIndex), [0, 0, 1, 1, 1])
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 0)
    }

    func testFirstAndLastAnomaliesAreRetainedConservatively() throws {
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

        XCTAssertEqual(leadingResult.routePoints.map(\.id), leading.map(\.id))
        XCTAssertEqual(trailingResult.routePoints.map(\.id), trailing.map(\.id))
        XCTAssertEqual(leadingResult.diagnostics.discardedCoordinatePointCount, 0)
        XCTAssertEqual(trailingResult.diagnostics.discardedCoordinatePointCount, 0)
    }

    func testSparseCadenceRelocatedClusterStillCreatesBoundary() throws {
        let points = [
            point(northMeters: 0, time: 0),
            point(northMeters: 20, time: 10),
            point(northMeters: 520, time: 300),
            point(northMeters: 820, time: 360),
            point(northMeters: 1_120, time: 420)
        ]

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(result.routePoints.map(\.routeSegmentIndex), [0, 0, 1, 1, 1])
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 1)
        XCTAssertEqual(
            result.routePoints[2].distanceFromStartMeters,
            result.routePoints[1].distanceFromStartMeters,
            accuracy: 0.5
        )
    }

    func testUniformSparseCadenceDoesNotCreateFalseBoundaries() throws {
        let points = (0..<6).map { index in
            point(
                northMeters: Double(index) * 500,
                time: Double(index) * 300
            )
        }

        let result = try processor.process(points, sortByTimestamp: false)

        XCTAssertEqual(Set(result.routePoints.map(\.routeSegmentIndex)), [0])
        XCTAssertEqual(result.diagnostics.inferredRouteGapCount, 0)
    }

    func testInferredGapPreservesMixedDistanceProvenanceBySourceSegment() throws {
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

        XCTAssertEqual(result.routePoints.map(\.routeSegmentIndex), [0, 0, 1, 1, 1, 2, 2])
        XCTAssertEqual(result.distanceSource, .mixed)
        XCTAssertEqual(
            result.distanceProvenance.segmentSources,
            [.coordinateDerived, .coordinateDerived, .deviceSupplied]
        )
        XCTAssertEqual(result.routePoints.last?.distanceFromStartMeters ?? -1, 160, accuracy: 2)
    }

    func testSuppliedDistanceSurvivesCoordinateCleanupWhileComputedDistanceExcludesSpike() throws {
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

        XCTAssertEqual(supplied.routePoints.map(\.id), [points[0].id, points[2].id])
        XCTAssertEqual(supplied.routePoints.last?.distanceFromStartMeters ?? -1, 200, accuracy: 0.001)
        XCTAssertEqual(supplied.distanceSource, .deviceSupplied)

        XCTAssertEqual(computed.routePoints.map(\.id), [points[0].id, points[2].id])
        XCTAssertEqual(computed.routePoints.last?.distanceFromStartMeters ?? -1, 20, accuracy: 1)
        XCTAssertEqual(computed.distanceSource, .coordinateDerived)
    }

    func testImpossibleSourceSpeedAndItsPaceAreRejectedButLegitimateSprintIsPreserved() throws {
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

        XCTAssertNil(result.routePoints[0].speedMetersPerSecond)
        XCTAssertNil(result.routePoints[0].paceSecondsPerKilometer)
        XCTAssertEqual(result.routePoints[1].speedMetersPerSecond ?? -1, 14, accuracy: 0.001)
        XCTAssertEqual(result.diagnostics.invalidSourceSpeedSampleCount, 1)
    }

    func testStaleZeroSourceSpeedIsReplacedByDerivedMovementSpeed() throws {
        var workout = RunWorkout(routePoints: [
            point(northMeters: 0, time: 0),
            point(northMeters: 30, time: 10, speedMetersPerSecond: 0)
        ])

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .computeFromCoordinates
        )

        XCTAssertEqual(workout.routePoints[1].speedMetersPerSecond ?? -1, 3, accuracy: 0.05)
        XCTAssertEqual(
            workout.routePoints[1].paceSecondsPerKilometer ?? -1,
            1_000 / 3,
            accuracy: 5
        )
        XCTAssertEqual(workout.qualityDiagnostics.invalidSourceSpeedSampleCount, 1)
    }

    func testPositiveSourceSpeedOnStationaryIntervalIsDiscarded() throws {
        let result = try RouteQualityProcessor().process([
            point(northMeters: 0, time: 0),
            point(northMeters: 0, time: 10, speedMetersPerSecond: 3)
        ])

        XCTAssertNil(result.routePoints[1].speedMetersPerSecond)
        XCTAssertNil(result.routePoints[1].paceSecondsPerKilometer)
        XCTAssertEqual(result.diagnostics.invalidSourceSpeedSampleCount, 1)
    }

    func testImpossibleDerivedSpeedFromSuppliedDistanceRemainsUnavailable() throws {
        var workout = RunWorkout(routePoints: [
            point(northMeters: 0, time: 0, suppliedDistance: 0),
            point(northMeters: 10, time: 1, suppliedDistance: 1_000)
        ])

        try WorkoutAnalyzer().normalizeAndAnalyze(
            &workout,
            distancePolicy: .useSuppliedDistancesWhenValid
        )

        XCTAssertNil(workout.routePoints[1].speedMetersPerSecond)
        XCTAssertNil(workout.routePoints[1].paceSecondsPerKilometer)
        XCTAssertEqual(workout.summary.averageSpeedMetersPerSecond, 0)
        XCTAssertEqual(workout.summary.averagePaceSecondsPerKilometer, 0)
    }

    func testHeartRateAndCadenceRemainSourceValues() throws {
        var first = point(northMeters: 0, time: 0)
        first.heartRateBPM = .infinity
        first.cadence = -12
        var second = point(northMeters: 20, time: 10)
        second.heartRateBPM = 500
        second.cadence = 0

        let result = try processor.process([first, second], sortByTimestamp: false)

        XCTAssertEqual(result.routePoints[0].heartRateBPM, .infinity)
        XCTAssertEqual(result.routePoints[0].cadence, -12)
        XCTAssertEqual(result.routePoints[1].heartRateBPM, 500)
        XCTAssertEqual(result.routePoints[1].cadence, 0)
    }

    func testMalformedCoordinatesAndAltitudesDoNotTrap() throws {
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

        XCTAssertEqual(result.routePoints.count, 2)
        XCTAssertNil(result.routePoints[0].altitudeMeters)
        XCTAssertEqual(result.routePoints[1].altitudeMeters, 20_000)
        XCTAssertEqual(result.diagnostics.invalidCoordinatePointCount, 1)
        XCTAssertEqual(result.diagnostics.discardedAltitudeSampleCount, 2)
        XCTAssertTrue(result.analysisWarnings.contains(.insufficientReliableElevation))
    }

    func testCancellationPropagatesAsCancellationError() {
        let policy = RouteQualityPolicy(cancellationCheckStride: 1)
        let processor = RouteQualityProcessor(policy: policy)
        let points = (0..<10).map { index in
            point(northMeters: Double(index) * 10, time: Double(index))
        }

        XCTAssertThrowsError(
            try processor.process(points, sortByTimestamp: false, isCancelled: { true })
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancellationAfterCoordinateProcessingHasBegunStillPropagates() {
        let policy = RouteQualityPolicy(cancellationCheckStride: 100)
        let processor = RouteQualityProcessor(policy: policy)
        let probe = CancellationProbe(cancelAfterCheckCount: 650)
        let points = (0..<20_000).map { index in
            point(northMeters: Double(index) * 2, time: Double(index))
        }

        XCTAssertThrowsError(
            try processor.process(
                points,
                sortByTimestamp: false,
                isCancelled: probe.shouldCancel
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertGreaterThan(probe.checkCount, 650)
    }

    func testCancellationDuringKernelCallTakesPrecedenceOverKernelError() {
        let processor = RouteQualityProcessor(
            policy: RouteQualityPolicy(maximumPlausibleRunningSpeedMetersPerSecond: .infinity)
        )
        let points = (0..<3).map { point(northMeters: Double($0) * 10, time: Double($0)) }

        XCTAssertThrowsError(
            try processor.processGeometry(points, distancePolicy: .computeFromCoordinates, isCancelled: { false })
        ) { error in
            XCTAssertEqual(error as? RouteQualityError, .invalidPolicy)
        }
        // The check before the kernel call passes; the next one is cancelled.
        let probe = CancellationProbe(cancelAfterCheckCount: 1)
        XCTAssertThrowsError(
            try processor.processGeometry(
                points, distancePolicy: .computeFromCoordinates, isCancelled: probe.shouldCancel
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancellationAfterQualityPassLeavesWorkoutUnchanged() throws {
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

        XCTAssertThrowsError(
            try WorkoutAnalyzer().normalizeAndAnalyze(
                &workout,
                distancePolicy: .computeFromCoordinates,
                policy: policy,
                isCancelled: analysisProbe.shouldCancel
            )
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(workout, original)
    }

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

        let clock = ContinuousClock()
        let start = clock.now
        let result = try processor.process(points, sortByTimestamp: false)
        let duration = start.duration(to: clock.now)

        XCTAssertEqual(result.routePoints.count, pointCount)
        let expectedDistance = GeoDistance.distanceMeters(
            fromLat: points[0].latitude,
            lon: points[0].longitude,
            toLat: points[pointCount - 1].latitude,
            lon: points[pointCount - 1].longitude
        )
        XCTAssertEqual(
            result.routePoints.last?.distanceFromStartMeters ?? -1,
            expectedDistance,
            accuracy: 1
        )
        XCTAssertLessThan(duration, .seconds(20), "100,000-point processing took \(duration)")
    }

    func testDuplicateCoordinatesProduceZeroStepDistance() throws {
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

        XCTAssertEqual(result.routePoints[1].distanceFromStartMeters, 0, accuracy: 1e-9)
        XCTAssertEqual(
            result.routePoints[2].distanceFromStartMeters,
            GeoDistance.distanceMeters(
                fromLat: points[1].latitude,
                lon: points[1].longitude,
                toLat: points[2].latitude,
                lon: points[2].longitude
            ),
            accuracy: 1e-6
        )
    }

    /// When full processing fails, the uncancellable fallback keeps the
    /// retained points' distances consistent with its coordinate-derived
    /// source: recompute from the same Core Location distance and keep the
    /// cumulative value across segment boundaries.
    func testUncancellableFallbackRecomputesCoordinateDistances() {
        var points = [
            point(northMeters: 0, time: 0, suppliedDistance: 900),
            point(northMeters: 30, time: 10, suppliedDistance: 400),
            point(northMeters: 75, time: 20, suppliedDistance: 4, segment: 1),
            point(northMeters: 110, time: 30, suppliedDistance: 12, segment: 1)
        ]
        // A non-finite timestamp makes the full processing path throw, so
        // processUncancellable has to use its fallback.
        points[1].timestamp = Date(timeIntervalSince1970: .nan)
        XCTAssertThrowsError(try processor.process(points, sortByTimestamp: false))

        let result = processor.processUncancellable(points, sortByTimestamp: false)
        let firstStep = GeoDistance.distanceMeters(
            fromLat: points[0].latitude, lon: points[0].longitude,
            toLat: points[1].latitude, lon: points[1].longitude
        )
        let secondStep = GeoDistance.distanceMeters(
            fromLat: points[2].latitude, lon: points[2].longitude,
            toLat: points[3].latitude, lon: points[3].longitude
        )

        XCTAssertEqual(result.distanceSource, .coordinateDerived)
        XCTAssertEqual(result.routePoints.map(\.id), points.map(\.id))
        XCTAssertEqual(result.routePoints[0].distanceFromStartMeters, 0, accuracy: 1e-6)
        XCTAssertEqual(result.routePoints[1].distanceFromStartMeters, firstStep, accuracy: 1e-6)
        XCTAssertEqual(result.routePoints[2].distanceFromStartMeters, firstStep, accuracy: 1e-6)
        XCTAssertEqual(
            result.routePoints[3].distanceFromStartMeters,
            firstStep + secondStep,
            accuracy: 1e-6
        )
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
