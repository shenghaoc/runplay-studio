import CoreGraphics
import Foundation
import Testing
@testable import RunPlayCore

#if DEBUG
// The synthetic preparer these tests inject is compiled only in DEBUG
// builds (see WorkoutVideoMapPreparation.swift); guard the whole suite so
// release-mode test builds — used by every benchmark script — still compile.
@Suite struct WorkoutVideoMapPreparerTests {
    @Test func testSyntheticPreparerMapsOnePixelPerValidPoint() async throws {
        let workout = sampleWorkout()
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let request = WorkoutVideoMapPreparationRequest(
            size: CGSize(width: 320, height: 180),
            appearance: .light,
            routes: RouteMapContent.segmentedRoutes(
                idPrefix: "t",
                points: workout.routePoints,
                style: .primary
            ),
            markers: RouteMapContent.endpointMarkers(points: workout.routePoints, idPrefix: "t"),
            routePoints: workout.routePoints
        )
        let prepared = try await preparer.prepare(request: request)
        #expect(prepared.routePointPixels.count == workout.routePoints.count)
        #expect(prepared.pixelWidth == 320)
        #expect(prepared.pixelHeight == 180)
        let valid = prepared.routePointPixels.compactMap { $0 }
        #expect(valid.count == workout.routePoints.count)
        for (index, pixel) in valid.enumerated() {
            #expect(pixel.routePointIndex == index)
            #expect(pixel.routePointID == workout.routePoints[index].id)
            #expect(pixel.routeSegmentIndex == workout.routePoints[index].routeSegmentIndex)
        }
    }

    @Test func testMarkerPixelDoesNotCrossSegments() {
        let p0 = WorkoutVideoRoutePixel(
            routePointID: UUID(),
            routePointIndex: 0,
            routeSegmentIndex: 0,
            point: CGPoint(x: 10, y: 10)
        )
        let p1 = WorkoutVideoRoutePixel(
            routePointID: UUID(),
            routePointIndex: 1,
            routeSegmentIndex: 0,
            point: CGPoint(x: 20, y: 10)
        )
        // Index 2 invalid in segment 0
        let p3 = WorkoutVideoRoutePixel(
            routePointID: UUID(),
            routePointIndex: 3,
            routeSegmentIndex: 1,
            point: CGPoint(x: 90, y: 10)
        )
        let pixels: [WorkoutVideoRoutePixel?] = [p0, p1, nil, p3]

        // Looking for segment 0 at invalid index 2 → should find p1 backward.
        let found = WorkoutVideoMapPreparation.markerPixel(
            routePointIndex: 2,
            routeSegmentIndex: 0,
            pixels: pixels
        )
        #expect(found == CGPoint(x: 20, y: 10))

        // Looking for segment 1 at index 2 (nil, wrong segment neighbors) → p3 forward.
        let foundSeg1 = WorkoutVideoMapPreparation.markerPixel(
            routePointIndex: 2,
            routeSegmentIndex: 1,
            pixels: pixels
        )
        #expect(foundSeg1 == CGPoint(x: 90, y: 10))

        // Empty segment yields nil.
        let none = WorkoutVideoMapPreparation.markerPixel(
            routePointIndex: 0,
            routeSegmentIndex: 9,
            pixels: pixels
        )
        #expect(none == nil)
    }

    @Test func testFirstAndLastNonNilPixelWithLeadingTrailingNils() {
        let pA = WorkoutVideoRoutePixel(
            routePointID: UUID(),
            routePointIndex: 1,
            routeSegmentIndex: 0,
            point: CGPoint(x: 11, y: 12)
        )
        let pB = WorkoutVideoRoutePixel(
            routePointID: UUID(),
            routePointIndex: 3,
            routeSegmentIndex: 0,
            point: CGPoint(x: 33, y: 34)
        )
        let sparse: [WorkoutVideoRoutePixel?] = [nil, pA, nil, pB, nil]
        #expect(WorkoutVideoMapPreparation.firstNonNilPixel(in: sparse) == pA)
        #expect(WorkoutVideoMapPreparation.lastNonNilPixel(in: sparse) == pB)

        let allNil: [WorkoutVideoRoutePixel?] = [nil, nil, nil]
        #expect(WorkoutVideoMapPreparation.firstNonNilPixel(in: allNil) == nil)
        #expect(WorkoutVideoMapPreparation.lastNonNilPixel(in: allNil) == nil)
        #expect(WorkoutVideoMapPreparation.firstNonNilPixel(in: []) == nil)
        #expect(WorkoutVideoMapPreparation.lastNonNilPixel(in: []) == nil)
    }

    @Test func testSyntheticPreparerLeavesNilForInvalidCoordinatesAndPreservesIndices() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(
                timestamp: start,
                latitude: 37.77,
                longitude: -122.42,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(1),
                latitude: .nan,
                longitude: -122.42,
                distanceFromStartMeters: 8,
                elapsedSeconds: 2
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(2),
                latitude: 37.771,
                longitude: -122.42,
                distanceFromStartMeters: 16,
                elapsedSeconds: 4
            )
        ]
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let width = 320
        let height = 180
        let request = WorkoutVideoMapPreparationRequest(
            size: CGSize(width: width, height: height),
            appearance: .light,
            routes: [],
            markers: [],
            routePoints: points
        )
        let prepared = try await preparer.prepare(request: request)

        #expect(prepared.routePointPixels.count == 3)
        #expect(prepared.routePointPixels[1] == nil)

        let first = try #require(prepared.routePointPixels[0])
        let last = try #require(prepared.routePointPixels[2])
        #expect(first.routePointIndex == 0)
        #expect(last.routePointIndex == 2)
        #expect(first.routePointID == points[0].id)
        #expect(last.routePointID == points[2].id)

        // Two valid points: order 0 at left pad, order 1 at right pad.
        #expect(abs(first.point.x - 40) <= 0.001)
        #expect(abs(last.point.x - Double(width - 40)) <= 0.001)
        #expect(abs(first.point.y - (Double(height) * 0.5)) <= 0.001)
        #expect(abs(last.point.y - (Double(height) * 0.5)) <= 0.001)

        #expect(WorkoutVideoMapPreparation.firstNonNilPixel(in: prepared.routePointPixels) == first)
        #expect(WorkoutVideoMapPreparation.lastNonNilPixel(in: prepared.routePointPixels) == last)
    }

    @Test func testSyntheticPreparerSingleValidPointCentersOnCanvas() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(
                timestamp: start,
                latitude: .nan,
                longitude: -122.42,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(1),
                latitude: 37.77,
                longitude: -122.42,
                distanceFromStartMeters: 8,
                elapsedSeconds: 2
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(2),
                latitude: .nan,
                longitude: -122.42,
                distanceFromStartMeters: 16,
                elapsedSeconds: 4
            )
        ]
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let width = 200
        let height = 100
        let request = WorkoutVideoMapPreparationRequest(
            size: CGSize(width: width, height: height),
            appearance: .dark,
            routes: [],
            markers: [],
            routePoints: points
        )
        let prepared = try await preparer.prepare(request: request)

        #expect(prepared.routePointPixels[0] == nil)
        #expect(prepared.routePointPixels[2] == nil)
        let only = try #require(prepared.routePointPixels[1])
        #expect(only.routePointIndex == 1)
        // Single valid point uses t = 0.5 → centered between side pads.
        let expectedX = 40 + 0.5 * Double(width - 80)
        #expect(abs(only.point.x - expectedX) <= 0.001)
        #expect(
            WorkoutVideoMapPreparation.firstNonNilPixel(in: prepared.routePointPixels) == only
        )
        #expect(
            WorkoutVideoMapPreparation.lastNonNilPixel(in: prepared.routePointPixels) == only
        )
    }

    @Test func testCancellationDuringSyntheticPrepare() async {
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let workout = sampleWorkout()
        let request = WorkoutVideoMapPreparationRequest(
            size: CGSize(width: 64, height: 36),
            appearance: .dark,
            routes: [],
            markers: [],
            routePoints: workout.routePoints
        )
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { task in
                task?.cancel()
            }
            do {
                _ = try await preparer.prepare(request: request)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }.value
        #expect(cancelled)
    }

    private func sampleWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<20 {
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(Double(i)),
                latitude: 37.77 + Double(i) * 0.0001,
                longitude: -122.42,
                distanceFromStartMeters: Double(i) * 8,
                elapsedSeconds: Double(i) * 2
            ))
        }
        return RunWorkout(routePoints: points)
    }
}
#endif
