import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

@Suite struct PersonalHeatmapAggregationOptimizationTests {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func testCellIDHashingPreservesCoordinateIdentityAndDictionaryUpdates() {
        let originID = PersonalHeatmapCellID(x: 0, y: 0)
        let xChanged = PersonalHeatmapCellID(x: 1, y: 0)
        let yChanged = PersonalHeatmapCellID(x: 0, y: 1)
        let negative = PersonalHeatmapCellID(x: -1, y: -1)
        let extremes = PersonalHeatmapCellID(x: .min, y: .max)

        #expect(Set([originID, xChanged, yChanged, negative, extremes]).count == 5)

        var counts: [PersonalHeatmapCellID: Int] = [:]
        for id in [originID, xChanged, yChanged, negative, extremes] {
            counts[id, default: 0] += 1
            counts[id, default: 0] += 1
        }

        #expect(counts.count == 5)
        #expect(counts.values.allSatisfy { $0 == 2 })
    }

    @Test func testCellIDCodableAndYThenXOrderingRemainStable() throws {
        let id = PersonalHeatmapCellID(x: .min, y: .max)
        let data = try JSONEncoder().encode(id)
        let object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: NSNumber]
        )

        #expect(Set(object.keys) == ["x", "y"])
        #expect(object["x"]?.int64Value == .min)
        #expect(object["y"]?.int64Value == .max)
        #expect(try JSONDecoder().decode(PersonalHeatmapCellID.self, from: data) == id)

        let ordered = [
            PersonalHeatmapCellID(x: 4, y: 1),
            PersonalHeatmapCellID(x: -2, y: 0),
            PersonalHeatmapCellID(x: 3, y: 0),
            PersonalHeatmapCellID(x: -5, y: 1)
        ].sorted()
        #expect(
            ordered == [
                PersonalHeatmapCellID(x: -2, y: 0),
                PersonalHeatmapCellID(x: 3, y: 0),
                PersonalHeatmapCellID(x: -5, y: 1),
                PersonalHeatmapCellID(x: 4, y: 1)
            ]
        )
    }

    @Test func testCapacityPolicyInitialAndLaterHintsAreBounded() {
        typealias Policy = PersonalHeatmapAggregationCapacityPolicy

        #expect(
            Policy.initialHint(cappedTotalRoutePointCount: 0, maximumRenderedCellCount: 5_000) == 64
        )
        #expect(
            Policy.initialHint(cappedTotalRoutePointCount: 17, maximumRenderedCellCount: 5_000) == 64
        )
        #expect(
            Policy.initialHint(cappedTotalRoutePointCount: 1_000, maximumRenderedCellCount: 10) == 640
        )
        #expect(
            Policy.initialHint(
                cappedTotalRoutePointCount: Int.max,
                maximumRenderedCellCount: Int.max
            ) == 262_144
        )
        #expect(
            Policy.renderedBudgetBound(maximumRenderedCellCount: Int.max) == 262_144
        )
        #expect(
            Policy.laterPassHint(previousAggregatedCellCount: 0, maximumRenderedCellCount: 5_000) == 64
        )
        #expect(
            Policy.laterPassHint(previousAggregatedCellCount: 129, maximumRenderedCellCount: 5_000) == 65
        )
        #expect(
            Policy.laterPassHint(previousAggregatedCellCount: 131, maximumRenderedCellCount: 5_000) == 66
        )
        #expect(
            Policy.laterPassHint(
                previousAggregatedCellCount: Int.max,
                maximumRenderedCellCount: Int.max
            ) == 262_144
        )
        #expect(
            Policy.laterPassHint(previousAggregatedCellCount: -1, maximumRenderedCellCount: 0) == 64
        )
    }

    @Test func testCapacityPolicyCapsDateEligibleRoutePointTotal() {
        #expect(
            PersonalHeatmapAggregationCapacityPolicy.cappedRoutePointCount(
                routePointCounts: [31, 47]
            ) == 78
        )
        #expect(
            PersonalHeatmapAggregationCapacityPolicy.cappedRoutePointCount(
                routePointCounts: [Int.max, 1]
            ) == 262_144
        )
    }

    @Test func testReservationPolicyDoesNotChangeCompleteSnapshot() throws {
        let workouts = (0..<8).map { workoutIndex in
            workout(
                name: "W\(workoutIndex)",
                points: route(
                    pointCount: 24,
                    latitude: 1.30 + Double(workoutIndex % 2) * 0.000_02,
                    longitude: 103.80
                ),
                startDate: origin.addingTimeInterval(Double(workoutIndex) * 60),
                distanceMeters: 500
            )
        }
        let configuration = PersonalHeatmapConfiguration(
            cellSizeMeters: 10,
            minimumWorkoutCount: 1,
            maximumRenderedCellCount: 1
        )

        let actual = try PersonalHeatmapBuilder().build(
            workouts: workouts,
            configuration: configuration
        )
        #expect(actual.diagnostics.adaptiveResolutionRetries > 0)

        // The complete snapshot, field by field. The values were taken from the
        // production builder once the golden digests pinned the engine; they
        // replace the comparison with the retired pre-migration builder, which
        // also compared the whole snapshot exactly.
        let expectedBounds = (
            minLatitude: 1.2949128620196582, maxLatitude: 1.3006670438748733,
            minLongitude: 103.79754138328568, maxLongitude: 103.80329704156355
        )
        #expect(actual.cells.count == 1)
        let cell = try #require(actual.cells.first)
        #expect(cell.id.x == 18_034)
        #expect(cell.id.y == 225)
        #expect(cell.workoutCount == 8)
        #expect(cell.normalizedIntensity == 1.0)
        #expect(cell.bounds.minLatitude == expectedBounds.minLatitude)
        #expect(cell.bounds.maxLatitude == expectedBounds.maxLatitude)
        #expect(cell.bounds.minLongitude == expectedBounds.minLongitude)
        #expect(cell.bounds.maxLongitude == expectedBounds.maxLongitude)

        #expect(actual.statistics.includedWorkoutCount == 8)
        #expect(actual.statistics.totalDistanceMeters == 4_000)
        #expect(actual.statistics.maximumOverlap == 8)
        #expect(actual.statistics.requestedCellSizeMeters == 10)
        #expect(actual.statistics.effectiveCellSizeMeters == 640)
        #expect(actual.statistics.resolutionWasAdjusted)
        #expect(actual.statistics.excludedUndatedWorkoutCount == 0)
        #expect(actual.statistics.excludedNoRouteWorkoutCount == 0)

        #expect(actual.diagnostics.totalCandidateWorkouts == 8)
        #expect(actual.diagnostics.includedWorkouts == 8)
        #expect(actual.diagnostics.excludedUndatedWorkouts == 0)
        #expect(actual.diagnostics.excludedNoRouteWorkouts == 0)
        #expect(actual.diagnostics.invalidRouteIntervalsSkipped == 0)
        #expect(actual.diagnostics.adaptiveResolutionRetries == 6)
        #expect(actual.diagnostics.requestedCellSizeMeters == 10)
        #expect(actual.diagnostics.effectiveCellSizeMeters == 640)
        #expect(actual.diagnostics.aggregatedCellCount == 1)
        #expect(actual.diagnostics.renderedCellCount == 1)

        #expect(actual.configuration.dateFilter == .allTime)
        #expect(actual.configuration.cellSizeMeters == 640)
        #expect(actual.configuration.minimumWorkoutCount == 1)
        #expect(actual.configuration.maximumRenderedCellCount == 1)
        #expect(actual.configuration.maximumIntervalMeters == 50_000)

        let bounds = try #require(actual.bounds)
        #expect(bounds.minLatitude == expectedBounds.minLatitude)
        #expect(bounds.maxLatitude == expectedBounds.maxLatitude)
        #expect(bounds.minLongitude == expectedBounds.minLongitude)
        #expect(bounds.maxLongitude == expectedBounds.maxLongitude)
    }

    /// Checks 1-5 come before the workout's cells are counted (append, build,
    /// adaptive pass, workout, after the kernel call); checks 6-8 are the
    /// counting checks at cells 0, 2,048 and 4,096, so cancellation lands
    /// inside the cross-workout counting.
    @Test func testCancellationDuringDirectConsumptionPublishesNoSnapshot() {
        let gate = CancellationGate(cancelOnCall: 8)
        let longInterval = [
            point(latitude: 0, longitude: 0, elapsed: 0),
            point(latitude: 0, longitude: 0.30, elapsed: 1)
        ]
        let workouts = [
            workout(
                name: "Long",
                points: longInterval,
                startDate: origin,
                distanceMeters: 33_000
            )
        ]
        var publishedSnapshot: PersonalHeatmapSnapshot?

        let error = #expect(throws: (any Error).self) {
            publishedSnapshot = try PersonalHeatmapBuilder().build(
                workouts: workouts,
                configuration: PersonalHeatmapConfiguration(
                    cellSizeMeters: 10,
                    maximumRenderedCellCount: 5_000,
                    maximumIntervalMeters: 50_000
                ),
                isCancelled: { gate.shouldCancel() }
            )
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(publishedSnapshot == nil)
        #expect(gate.callCount >= 8)
    }

    private func route(
        pointCount: Int,
        latitude: Double = 1.30,
        longitude: Double = 103.80
    ) -> [RoutePoint] {
        (0..<pointCount).map { index in
            point(
                latitude: latitude,
                longitude: longitude + Double(index) * 0.000_02,
                distance: Double(index) * 2,
                elapsed: Double(index),
                segment: index / 16
            )
        }
    }

    private func point(
        latitude: Double,
        longitude: Double,
        distance: Double = 0,
        elapsed: Double,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: origin.addingTimeInterval(elapsed),
            latitude: latitude,
            longitude: longitude,
            distanceFromStartMeters: distance,
            elapsedSeconds: elapsed,
            routeSegmentIndex: segment
        )
    }

    private func workout(
        name: String,
        points: [RoutePoint],
        startDate: Date?,
        distanceMeters: Double? = nil
    ) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: startDate),
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: distanceMeters ?? Double(points.count),
                totalElapsedSeconds: points.last?.elapsedSeconds ?? 0
            )
        )
    }
}

private final class CancellationGate: Sendable {
    private let cancelOnCall: Int
    private let calls = Mutex(0)

    init(cancelOnCall: Int) {
        self.cancelOnCall = cancelOnCall
    }

    private(set) var callCount: Int {
        get { calls.withLock { $0 } }
        set { calls.withLock { $0 = newValue } }
    }

    func shouldCancel() -> Bool {
        calls.withLock {
            $0 += 1
            return $0 >= cancelOnCall
        }
    }
}
