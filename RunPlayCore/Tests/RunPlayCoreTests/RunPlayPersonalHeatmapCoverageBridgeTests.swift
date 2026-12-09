import Foundation
import Testing
@testable import RunPlayCore

struct RunPlayPersonalHeatmapCoverageBridgeTests {
    private let origin = Date(timeIntervalSince1970: 1_700_000_000)

    private func point(
        latitude: Double,
        longitude: Double,
        index: Int,
        segment: Int = 0
    ) -> RoutePoint {
        RoutePoint(
            timestamp: origin.addingTimeInterval(Double(index)),
            latitude: latitude,
            longitude: longitude,
            routeSegmentIndex: segment
        )
    }

    /// Both entry points of one workout of `batch`: the cell array and the
    /// direct dictionary increment must hold the same cells and the same counts.
    private func assertAccumulationParity(
        batch: RunPlayPersonalHeatmapPreparedBatch,
        workoutIndex: Int,
        maximumIntervalMeters: Double,
        label: Comment
    ) throws -> RunPlayPersonalHeatmapWorkoutCoverage {
        let arrayCoverage = try batch.coverage(
            workoutIndex: workoutIndex,
            cellSizeMeters: 10,
            maximumIntervalMeters: maximumIntervalMeters,
            maximumCellsPerInterval: 10_000,
            isCancelled: { false }
        )
        var counts: [PersonalHeatmapCellID: Int] = [:]
        let metadata = try batch.accumulateCoverage(
            workoutIndex: workoutIndex,
            cellSizeMeters: 10,
            maximumIntervalMeters: maximumIntervalMeters,
            maximumCellsPerInterval: 10_000,
            into: &counts,
            isCancelled: { false }
        )
        let expectedCounts = Dictionary(
            uniqueKeysWithValues: arrayCoverage.cells.map { ($0, 1) }
        )

        #expect(counts == expectedCounts, label)
        #expect(metadata.cellCount == arrayCoverage.cells.count, label)
        #expect(metadata.validProjectedPointCount == arrayCoverage.validProjectedPointCount, label)
        #expect(metadata.effectiveSegmentCount == arrayCoverage.effectiveSegmentCount, label)
        #expect(metadata.invalidIntervalCount == arrayCoverage.invalidIntervalCount, label)
        return arrayCoverage
    }

    @Test
    func testEmptyWorkoutRoute() throws {
        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [[]],
            isCancelled: { false }
        )
        let result = try batch.coverage(
            workoutIndex: 0,
            cellSizeMeters: 10.0,
            maximumIntervalMeters: 500.0,
            maximumCellsPerInterval: 10_000,
            isCancelled: { false }
        )
        #expect(result.cells.isEmpty)
        #expect(result.validProjectedPointCount == 0)
        #expect(result.effectiveSegmentCount == 0)
        #expect(result.invalidIntervalCount == 0)
    }

    /// One batch of three workouts, one per adapter partition. Each workout
    /// index reads its own sample range, so the counts below differ per row.
    @Test
    func testDirectAccumulationMatchesArrayCoverageFixtureMatrix() throws {
        let loopCoordinates = [
            (1.3000, 103.8000),
            (1.3000, 103.8010),
            (1.3010, 103.8010),
            (1.3010, 103.8000),
            (1.3000, 103.8000)
        ]
        let loop = loopCoordinates.enumerated().map {
            point(latitude: $0.element.0, longitude: $0.element.1, index: $0.offset)
        }
        let oversizedInterval = [
            point(latitude: 1.30, longitude: 103.80, index: 0),
            point(latitude: 1.40, longitude: 103.90, index: 1)
        ]
        let negativeIndexes = [
            point(latitude: -33.86, longitude: -122.42, index: 0),
            point(latitude: -33.861, longitude: -122.421, index: 1)
        ]
        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [loop, oversizedInterval, negativeIndexes],
            isCancelled: { false }
        )

        // Partition: many cells from one closed segment, first workout of the batch.
        let loopCoverage = try assertAccumulationParity(
            batch: batch, workoutIndex: 0, maximumIntervalMeters: 50_000, label: "many cells"
        )
        #expect(loopCoverage.cells.count > loop.count)
        #expect(loopCoverage.validProjectedPointCount == 5)
        #expect(loopCoverage.effectiveSegmentCount == 1)
        #expect(loopCoverage.invalidIntervalCount == 0)

        // Partition: an interval above the maximum gives a non-zero invalid-interval count.
        let oversizedCoverage = try assertAccumulationParity(
            batch: batch, workoutIndex: 1, maximumIntervalMeters: 100, label: "oversized interval"
        )
        #expect(oversizedCoverage.validProjectedPointCount == 2)
        #expect(oversizedCoverage.effectiveSegmentCount == 1)
        #expect(oversizedCoverage.invalidIntervalCount == 1)

        // Partition: south-west coordinates give negative cell indexes, last workout of the batch.
        let negativeCoverage = try assertAccumulationParity(
            batch: batch, workoutIndex: 2, maximumIntervalMeters: 50_000, label: "negative cell indexes"
        )
        #expect(!negativeCoverage.cells.isEmpty)
        #expect(negativeCoverage.cells.allSatisfy { $0.x < 0 && $0.y < 0 })
        #expect(negativeCoverage.validProjectedPointCount == 2)
        #expect(negativeCoverage.invalidIntervalCount == 0)
    }

    @Test
    func testDirectAccumulationTwiceProducesCountTwo() throws {
        let route = (0..<20).map {
            point(
                latitude: 1.30,
                longitude: 103.80 + Double($0) * 0.000_1,
                index: $0
            )
        }
        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [route],
            isCancelled: { false }
        )
        var counts: [PersonalHeatmapCellID: Int] = [:]
        let first = try batch.accumulateCoverage(
            workoutIndex: 0,
            cellSizeMeters: 10,
            maximumIntervalMeters: 50_000,
            maximumCellsPerInterval: 10_000,
            into: &counts,
            isCancelled: { false }
        )
        let second = try batch.accumulateCoverage(
            workoutIndex: 0,
            cellSizeMeters: 10,
            maximumIntervalMeters: 50_000,
            maximumCellsPerInterval: 10_000,
            into: &counts,
            isCancelled: { false }
        )

        #expect(first == second)
        #expect(counts.count == first.cellCount)
        #expect(counts.values.allSatisfy { $0 == 2 })
    }

    @Test
    func testDirectAccumulationMakesOneEngineCallAndRepeatsExactly() throws {
        let route = [
            point(latitude: 0, longitude: 0, index: 0),
            point(latitude: 0, longitude: 0.03, index: 1)
        ]
        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [route],
            isCancelled: { false }
        )
        var counts: [PersonalHeatmapCellID: Int] = [:]

        let first = try batch.profiledAccumulateCoverage(
            workoutIndex: 0,
            cellSizeMeters: 1,
            maximumIntervalMeters: 5_000,
            maximumCellsPerInterval: 10_000,
            into: &counts,
            isCancelled: { false }
        )
        let second = try batch.profiledAccumulateCoverage(
            workoutIndex: 0,
            cellSizeMeters: 1,
            maximumIntervalMeters: 5_000,
            maximumCellsPerInterval: 10_000,
            into: &counts,
            isCancelled: { false }
        )

        #expect(first.metadata.cellCount > 64)
        #expect(first.profile.engineCallCount == 1)
        #expect(second.profile.engineCallCount == 1)
        #expect(second.metadata == first.metadata)
        #expect(counts.values.allSatisfy { $0 == 2 })
    }

    @Test
    func testSinglePointWorkoutRoute() throws {
        let route = [RoutePoint(timestamp: Date(), latitude: 37.7749, longitude: -122.4194, routeSegmentIndex: 0)]
        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [route],
            isCancelled: { false }
        )
        let result = try batch.coverage(
            workoutIndex: 0,
            cellSizeMeters: 10.0,
            maximumIntervalMeters: 500.0,
            maximumCellsPerInterval: 10_000,
            isCancelled: { false }
        )
        #expect(result.cells.count == 1)
        #expect(result.validProjectedPointCount == 1)
        #expect(result.effectiveSegmentCount == 1)
        #expect(result.invalidIntervalCount == 0)
    }

    @Test
    func testCancellationSupport() throws {
        let route = (0..<4_096).map {
            point(
                latitude: 37.7749,
                longitude: -122.4194 + Double($0) * 0.000_001,
                index: $0
            )
        }

        // Site: entry of `prepare`.
        #expect(throws: CancellationError.self) {
            _ = try RunPlayPersonalHeatmapCoverageBridge.prepare(
                workoutRoutes: [route],
                isCancelled: { true }
            )
        }

        // Site: the 2,048th converted point in `prepare`.
        let conversionGate = BridgeCancellationGate(cancelOnCall: 2)
        #expect(throws: CancellationError.self) {
            _ = try RunPlayPersonalHeatmapCoverageBridge.prepare(
                workoutRoutes: [route],
                isCancelled: { conversionGate.shouldCancel() }
            )
        }
        #expect(conversionGate.callCount == 2)

        let batch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [route],
            isCancelled: { false }
        )

        // Site: before the engine call; the dictionary keeps its content.
        var beforeNativeCounts = [
            PersonalHeatmapCellID(x: 7, y: 9): 3
        ]
        #expect(throws: CancellationError.self) {
            _ = try batch.accumulateCoverage(
                workoutIndex: 0,
                cellSizeMeters: 10,
                maximumIntervalMeters: 500,
                maximumCellsPerInterval: 10_000,
                into: &beforeNativeCounts,
                isCancelled: { true }
            )
        }
        #expect(beforeNativeCounts == [PersonalHeatmapCellID(x: 7, y: 9): 3])

        // Site: after the engine call; nothing is accumulated.
        let afterNativeGate = BridgeCancellationGate(cancelOnCall: 2)
        var afterNativeCounts: [PersonalHeatmapCellID: Int] = [:]
        #expect(throws: CancellationError.self) {
            _ = try batch.accumulateCoverage(
                workoutIndex: 0,
                cellSizeMeters: 10,
                maximumIntervalMeters: 500,
                maximumCellsPerInterval: 10_000,
                into: &afterNativeCounts,
                isCancelled: { afterNativeGate.shouldCancel() }
            )
        }
        #expect(afterNativeCounts.isEmpty)
        #expect(afterNativeGate.callCount == 2)

        // Site: between cell chunks; exactly one 2,048-cell chunk is consumed.
        let longIntervalBatch = try RunPlayPersonalHeatmapCoverageBridge.prepare(
            workoutRoutes: [[
                point(latitude: 0, longitude: 0, index: 0),
                point(latitude: 0, longitude: 0.30, index: 1)
            ]],
            isCancelled: { false }
        )
        let consumptionGate = BridgeCancellationGate(cancelOnCall: 4)
        var partialLocalCounts: [PersonalHeatmapCellID: Int] = [:]
        #expect(throws: CancellationError.self) {
            _ = try longIntervalBatch.accumulateCoverage(
                workoutIndex: 0,
                cellSizeMeters: 10,
                maximumIntervalMeters: 50_000,
                maximumCellsPerInterval: 10_000,
                into: &partialLocalCounts,
                isCancelled: { consumptionGate.shouldCancel() }
            )
        }
        #expect(partialLocalCounts.count == 2_048)
        #expect(partialLocalCounts.values.allSatisfy { $0 == 1 })
        #expect(consumptionGate.callCount == 4)
    }
}

private final class BridgeCancellationGate: @unchecked Sendable {
    private let cancelOnCall: Int
    private let lock = NSLock()
    private var calls = 0

    init(cancelOnCall: Int) {
        self.cancelOnCall = cancelOnCall
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func shouldCancel() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return calls >= cancelOnCall
    }
}
