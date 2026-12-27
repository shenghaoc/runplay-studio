import Foundation
import MapKit
import RunPlayCore
import Testing

@Suite struct RouteMapDataTests {

    @Test func testAreasFromSnapshotHaveStableIDsAndPolygonOrder() {
        let cellID = PersonalHeatmapCellID(x: 10, y: -3)
        let bounds = PersonalHeatmapProjection.cellBounds(id: cellID, cellSizeMeters: 50)!
        let cell = PersonalHeatmapCell(
            id: cellID,
            workoutCount: 3,
            normalizedIntensity: 0.7,
            bounds: bounds
        )
        let snapshot = PersonalHeatmapSnapshot(
            cells: [cell],
            statistics: PersonalHeatmapSnapshot.empty(configuration: PersonalHeatmapConfiguration()).statistics,
            configuration: PersonalHeatmapConfiguration()
        )

        let areas = RouteMapContent.areas(from: snapshot)
        #expect(areas.count == 1)
        #expect(areas[0].id == "heatmap-10--3")
        #expect(areas[0].workoutCount == 3)
        #expect(abs(areas[0].normalizedIntensity - 0.7) <= 1e-9)
        // Closed ring: 5 coordinates (SW→SE→NE→NW→SW).
        #expect(areas[0].coordinates.count == 5)
        #expect(areas[0].coordinates.first == areas[0].coordinates.last)
    }

    @Test func testMapRectFromAreasOnly() {
        let coords = [
            RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!,
            RouteMapCoordinate(latitude: 1.30, longitude: 103.81)!,
            RouteMapCoordinate(latitude: 1.31, longitude: 103.81)!,
            RouteMapCoordinate(latitude: 1.31, longitude: 103.80)!,
            RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!
        ]
        let area = RouteMapArea(
            id: "a",
            coordinates: coords,
            normalizedIntensity: 0.5,
            workoutCount: 2
        )
        let rect = RouteMapContent.mapRect(routes: [], areas: [area])
        #expect(rect != nil)
        #expect(rect!.width > 0)
        #expect(rect!.height > 0)
    }

    @Test func testTheFittedMapRectKeepsAMarginOnEverySide() throws {
        let route = RouteMapLine(
            id: "r",
            coordinates: [
                RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!,
                RouteMapCoordinate(latitude: 1.32, longitude: 103.82)!
            ],
            style: .primary
        )
        let tight = try #require(RouteMapContent.mapRect(routes: [route]))
        let fitted = try #require(RouteMapContent.fittedMapRect(routes: [route]))
        let margin = MapSnapshotRegionPlanner.paddingFraction
        #expect(abs((tight.minX - fitted.minX) - tight.width * margin) < 1)
        #expect(abs((fitted.maxX - tight.maxX) - tight.width * margin) < 1)
        #expect(abs((tight.minY - fitted.minY) - tight.height * margin) < 1)
        #expect(abs((fitted.maxY - tight.maxY) - tight.height * margin) < 1)
        #expect(RouteMapContent.fittedMapRect() == nil)

        for aspectRatio in [0.5, 3.0] {
            let shaped = try #require(RouteMapContent.fittedMapRect(routes: [route], aspectRatio: aspectRatio))
            #expect(abs(shaped.width / shaped.height - aspectRatio) < 0.001)
            #expect(shaped.insetBy(dx: -1, dy: -1).contains(fitted))
            #expect(abs(shaped.midX - fitted.midX) < 1 && abs(shaped.midY - fitted.midY) < 1)
        }
    }

    @Test func testMapRectFromRoutesAndAreas() {
        let route = RouteMapLine(
            id: "r",
            coordinates: [
                RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!,
                RouteMapCoordinate(latitude: 1.32, longitude: 103.82)!
            ],
            style: .primary
        )
        let area = RouteMapArea(
            id: "a",
            coordinates: [
                RouteMapCoordinate(latitude: 1.29, longitude: 103.79)!,
                RouteMapCoordinate(latitude: 1.29, longitude: 103.83)!,
                RouteMapCoordinate(latitude: 1.33, longitude: 103.83)!,
                RouteMapCoordinate(latitude: 1.33, longitude: 103.79)!,
                RouteMapCoordinate(latitude: 1.29, longitude: 103.79)!
            ],
            normalizedIntensity: 1,
            workoutCount: 1
        )
        let combined = RouteMapContent.mapRect(routes: [route], areas: [area])
        let routesOnly = RouteMapContent.mapRect(routes: [route])
        #expect(combined != nil)
        #expect(routesOnly != nil)
        // Routes alone: the minimum span still gives a rect with a width.
        #expect(routesOnly!.width > 0)
        // Combined should be at least as large as routes-only.
        #expect(combined!.width >= routesOnly!.width - 1)
        #expect(combined!.height >= routesOnly!.height - 1)
    }

    @Test func testEmptyMapRectIsNil() {
        #expect(RouteMapContent.mapRect(routes: [], areas: []) == nil)
        #expect(RouteMapContent.mapRect(routes: []) == nil)
    }

    @Test func testCameraPlanWithAreas() {
        let area = RouteMapArea(
            id: "a",
            coordinates: [
                RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!,
                RouteMapCoordinate(latitude: 1.30, longitude: 103.81)!,
                RouteMapCoordinate(latitude: 1.31, longitude: 103.81)!,
                RouteMapCoordinate(latitude: 1.31, longitude: 103.80)!,
                RouteMapCoordinate(latitude: 1.30, longitude: 103.80)!
            ],
            normalizedIntensity: 0.4,
            workoutCount: 1
        )
        let plan = RouteMapContent.cameraPlan(routes: [], areas: [area])
        #expect(plan != nil)
        #expect(plan!.distance > 0)
    }
}

// MARK: - Highlighted range overlay (personal-record windows)

@Suite struct RouteMapHighlightTests {

    /// Synthetic route: 0–5 km in one segment, a pause (distance plateau)
    /// across a relocation into segment 1, then 5–12 km. A 10 km record
    /// window [0, 10 km] spans the pause in cumulative distance.
    private func makePausedRoute() -> [RoutePoint] {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        var elapsed = 0.0
        for index in 0...120 {
            let distance = Double(index) * 100
            let relocated = distance >= 5_000
            let lat = (relocated ? 38.2 : 37.7) + (distance - (relocated ? 5_000 : 0)) / 111_000
            let lon = -122.42 + distance / 90_000
            points.append(RoutePoint(
                timestamp: start.addingTimeInterval(elapsed),
                latitude: lat,
                longitude: lon,
                distanceFromStartMeters: distance,
                elapsedSeconds: elapsed,
                routeSegmentIndex: relocated ? 1 : 0
            ))
            if index == 50 {
                // Pause: 600 s of elapsed time at the same distance.
                elapsed += 600
                points.append(RoutePoint(
                    timestamp: start.addingTimeInterval(elapsed),
                    latitude: lat,
                    longitude: lon,
                    distanceFromStartMeters: distance,
                    elapsedSeconds: elapsed,
                    routeSegmentIndex: 1
                ))
            }
            elapsed += 24
        }
        return points
    }

    @Test func testWindowSpanningPauseSplitsHighlightPerSegment() {
        let points = makePausedRoute()
        let lines = RouteMapContent.highlightedRangeLines(
            idPrefix: "route",
            points: points,
            startDistanceMeters: 0,
            endDistanceMeters: 10_000
        )

        // One line per covered segment — the overlay never bridges the
        // relocation gap with a single polyline.
        #expect(lines.count == 2, "window spans a pause; overlay must split per segment")
        #expect(lines.allSatisfy { $0.style == .highlight })
        #expect(lines.allSatisfy { $0.coordinates.count >= 2 })

        // Segment-0 side covers [0, 5000]; segment-1 side covers the rest.
        let segmentZeroLatitudes = lines[0].coordinates.map(\.latitude)
        #expect(
            segmentZeroLatitudes.allSatisfy { $0 < 38.0 },
            "first line stays on the pre-pause side of the relocation"
        )
        let segmentOneLatitudes = lines[1].coordinates.map(\.latitude)
        #expect(
            segmentOneLatitudes.allSatisfy { $0 > 38.0 },
            "second line stays on the relocated side"
        )
    }

    @Test func testHighlightBoundaryInterpolatesInsideASegment() {
        let points = makePausedRoute()
        // End boundary at 7'350 m falls strictly inside segment 1 between
        // the 7'300 and 7'400 samples: the overlay interpolates it exactly.
        let lines = RouteMapContent.highlightedRangeLines(
            idPrefix: "route",
            points: points,
            startDistanceMeters: 7_000,
            endDistanceMeters: 7_350
        )
        #expect(lines.count == 1)
        let line = lines[0]
        #expect(
            line.coordinates.count == 5,
            "samples at 7000/7100/7200/7300 plus the interpolated 7350 boundary"
        )
        // All coordinates live on the relocated side; nothing crosses the gap.
        #expect(line.coordinates.map(\.latitude).allSatisfy { $0 > 38.0 })
    }

    @Test func testWindowInsideGapProducesNoLine() {
        let points = makePausedRoute()
        // The pause is a zero-distance plateau: no window can sit inside it,
        // but a degenerate/inverted range must still produce nothing.
        #expect(
            RouteMapContent.highlightedRangeLines(
            idPrefix: "route",
            points: points,
            startDistanceMeters: 4_000,
            endDistanceMeters: 4_000
        ).isEmpty
        )
        // A window with no valid coordinates inside (beyond the route) is empty.
        #expect(
            RouteMapContent.highlightedRangeLines(
            idPrefix: "route",
            points: points,
            startDistanceMeters: 20_000,
            endDistanceMeters: 21_000
        ).isEmpty
        )
    }
}
