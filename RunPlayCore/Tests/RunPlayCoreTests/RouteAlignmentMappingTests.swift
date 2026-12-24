import Foundation
import Testing
@testable import RunPlayCore

@Suite struct RouteAlignmentMappingTests {
    private let aligner = ConstrainedDynamicTimeWarpingAligner()
    private let metricsService = RouteAlignmentMetricsService()

    @Test func testMappingAtBeginMiddleEnd() throws {
        let workout = makeWorkout(distanceMeters: 2_500)
        let snapshot = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout)
        )
        #expect(
            snapshot.availability.isAvailable,
            "availability=\(snapshot.availability) blocks=\(snapshot.blocks.count) aligned=\(snapshot.totalAlignedDistanceMeters) diag=\(snapshot.diagnostics)"
        )
        let total = snapshot.totalAlignedDistanceMeters
        #expect(total > 0)

        let start = try #require(snapshot.positions(atAlignedProgress: 0))
        let mid = try #require(snapshot.positions(atAlignedProgress: total / 2))
        let end = try #require(snapshot.positions(atAlignedProgress: total))

        #expect(abs(start.alignedProgressMeters - 0) <= 1e-6)
        #expect(mid.primaryDistanceMeters > start.primaryDistanceMeters)
        #expect(end.primaryDistanceMeters > mid.primaryDistanceMeters)
        #expect(abs(end.alignedProgressMeters - total) <= 1e-6)
    }

    @Test func testNonFiniteAndOutOfRangeClamp() throws {
        let workout = makeWorkout(distanceMeters: 2_000)
        let snapshot = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout)
        )
        #expect(snapshot.positions(atAlignedProgress: .nan) == nil)
        let total = snapshot.totalAlignedDistanceMeters
        let below = try #require(snapshot.positions(atAlignedProgress: -50))
        let above = try #require(snapshot.positions(atAlignedProgress: total + 500))
        #expect(abs(below.alignedProgressMeters - 0) <= 1e-6)
        #expect(abs(above.alignedProgressMeters - total) <= 1e-6)
    }

    @Test func testEmptySnapshotReturnsNilMapping() {
        let empty = RouteAlignmentSnapshot.unavailable(reason: .insufficientRouteData)
        #expect(empty.positions(atAlignedProgress: 100) == nil)
        #expect(empty.totalAlignedDistanceMeters == 0)
    }

    @Test func testMatchedClocksExcludeUnmatchedPrefix() throws {
        let base = makeWorkout(distanceMeters: 3_000)
        // Offset comparison so prefix differs; clocks should still start at block start.
        let offsetPoints = base.routePoints.map { point in
            RoutePoint(
                timestamp: point.timestamp,
                latitude: point.latitude + 0.0007, // ~80 m north
                longitude: point.longitude,
                distanceFromStartMeters: point.distanceFromStartMeters,
                elapsedSeconds: point.elapsedSeconds + 60,
                paceSecondsPerKilometer: 300,
                routeSegmentIndex: point.routeSegmentIndex
            )
        }
        let offset = RunWorkout(routePoints: offsetPoints)
        let snapshot = try aligner.align(
            primary: base,
            comparison: offset,
            primaryContext: WorkoutAnalysisContext(workout: base),
            comparisonContext: WorkoutAnalysisContext(workout: offset)
        )
        // The route runs north, so this is the same line started about 80 m
        // further along: the pair of
        // `DynamicTimeWarpingRouteAlignerTests.testModestPrefixOffsetStillAligns`.
        #expect(snapshot.availability.isAvailable, "availability=\(snapshot.availability)")
        let progress = snapshot.totalAlignedDistanceMeters * 0.5
        let position = try #require(snapshot.positions(atAlignedProgress: progress))
        let block = try #require(
            snapshot.blocks.indices.contains(position.blockIndex) ? snapshot.blocks[position.blockIndex] : nil
        )
        let blockStart = try #require(block.anchors.first)
        let metrics = metricsService.metrics(
            atAlignedProgress: progress,
            snapshot: snapshot,
            primary: base,
            comparison: offset,
            primaryContext: WorkoutAnalysisContext(workout: base),
            comparisonContext: WorkoutAnalysisContext(workout: offset)
        )
        // Each run covers 3 m each second, so a matched clock is the distance
        // matched since the block start, divided by 3. It includes neither
        // the time before the block start nor the 60 s at which the
        // comparison's recorded clock starts.
        #expect(position.primaryDistanceMeters > blockStart.primaryDistanceMeters)
        #expect(
            try abs(#require(metrics.primaryElapsedSeconds) - ((position.primaryDistanceMeters - blockStart.primaryDistanceMeters) / 3)) <= 0.01
        )
        #expect(
            try abs(#require(metrics.comparisonElapsedSeconds) - ((position.comparisonDistanceMeters - blockStart.comparisonDistanceMeters) / 3)) <= 0.01
        )
    }

    @Test func testChartPointsAreBoundedAndBlockAware() throws {
        let workout = makeWorkout(distanceMeters: 3_000)
        let snapshot = try aligner.align(
            primary: workout,
            comparison: workout,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout)
        )
        let points = metricsService.chartPoints(
            snapshot: snapshot,
            primaryContext: WorkoutAnalysisContext(workout: workout),
            comparisonContext: WorkoutAnalysisContext(workout: workout),
            policy: .default
        )
        #expect(snapshot.availability.isAvailable, "availability=\(snapshot.availability)")
        #expect(points.count <= RouteAlignmentPolicy.default.maximumChartSampleCount)
        #expect(!points.isEmpty)
        #expect(points.allSatisfy { $0.alignedProgressMeters.isFinite })
    }

    private func makeWorkout(distanceMeters: Double) -> RunWorkout {
        let start = Date()
        var points: [RoutePoint] = []
        var d = 0.0
        while d <= distanceMeters {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(d / 3),
                latitude: 37.7749 + d / 111_000,
                longitude: -122.4194,
                distanceFromStartMeters: d,
                elapsedSeconds: d / 3,
                paceSecondsPerKilometer: 300,
                routeSegmentIndex: 0
            ))
            if d >= distanceMeters { break }
            d = min(distanceMeters, d + 20)
        }
        return RunWorkout(routePoints: points)
    }
}
