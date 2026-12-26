import Foundation
import MapKit
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct RouteMapCanvasTests {
    @Test func testRouteFiltersInvalidCoordinates() {
        let points = [
            makePoint(latitude: 1.30, longitude: 103.80, distance: 0),
            makePoint(latitude: .nan, longitude: 103.81, distance: 100),
            makePoint(latitude: 1.31, longitude: 181, distance: 200),
            makePoint(latitude: 1.32, longitude: 103.82, distance: 300)
        ]

        let route = route(id: "route", points: points, style: .primary)

        #expect(route.coordinates.count == 2)
        #expect(route.coordinates.first?.latitude == 1.30)
        #expect(route.coordinates.last?.longitude == 103.82)
    }

    @Test func testNormalizedMapGeometryExcludesRejectedTeleport() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 103, distanceFromStartMeters: 0, elapsedSeconds: 0),
            RoutePoint(timestamp: start.addingTimeInterval(10), latitude: 1.009, longitude: 103, distanceFromStartMeters: 0, elapsedSeconds: 10),
            RoutePoint(timestamp: start.addingTimeInterval(20), latitude: 1.000_18, longitude: 103, distanceFromStartMeters: 0, elapsedSeconds: 20)
        ]
        let normalized = try RouteQualityProcessor().process(points).routePoints

        let routes = RouteMapContent.segmentedRoutes(
            idPrefix: "normalized",
            points: normalized,
            style: .primary
        )

        #expect(normalized.count == 2)
        #expect(routes.count == 1)
        #expect(routes[0].coordinates.count == 2)
        #expect((routes[0].coordinates.map(\.latitude).max() ?? .infinity) < 1.001)
    }

    @Test func testInferredGapProducesDisconnectedMapLines() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [0.0, 20, 520, 540, 560].enumerated().map { index, metres in
            RoutePoint(
                timestamp: start.addingTimeInterval(Double(index) * 10),
                latitude: 1 + metres / 111_132,
                longitude: 103,
                distanceFromStartMeters: 0,
                elapsedSeconds: Double(index) * 10
            )
        }
        let normalized = try RouteQualityProcessor().process(points).routePoints

        let routes = RouteMapContent.segmentedRoutes(
            idPrefix: "gap",
            points: normalized,
            style: .primary
        )

        #expect(routes.count == 2)
        #expect(routes.map { $0.coordinates.count } == [2, 3])
    }


    @Test func testEndpointMarkersUseFirstAndLastValidCoordinates() {
        let points = [
            makePoint(latitude: .nan, longitude: 103.79, distance: 0),
            makePoint(latitude: 1.30, longitude: 103.80, distance: 100),
            makePoint(latitude: 1.31, longitude: 103.81, distance: 200)
        ]

        let markers = RouteMapContent.endpointMarkers(points: points, idPrefix: "test")

        #expect(markers.map(\.id) == ["test-start", "test-finish"])
        #expect(markers.first?.coordinate.latitude == 1.30)
        #expect(markers.last?.coordinate.latitude == 1.31)
    }

    @Test func testCurrentMarkerRejectsInvalidIndexAndCoordinate() {
        let points = [
            makePoint(latitude: 1.30, longitude: 103.80, distance: 0),
            makePoint(latitude: .infinity, longitude: 103.81, distance: 100)
        ]

        #expect(RouteMapContent.currentMarker(points: points, index: 0) != nil)
        #expect(RouteMapContent.currentMarker(points: points, index: 1) == nil)
        #expect(RouteMapContent.currentMarker(points: points, index: 2) == nil)
        #expect(RouteMapContent.currentMarker(points: points, index: -1) == nil)
    }

    @Test func testDistanceMarkerUsesInterpolatedRouteCoordinate() throws {
        let points = [
            makePoint(latitude: 1.30, longitude: 103.80, distance: 0),
            makePoint(latitude: 1.32, longitude: 103.84, distance: 1_000)
        ]

        let marker = try #require(RouteMapContent.marker(
            points: points,
            distance: 250,
            id: "selected",
            title: "Selected",
            style: .primaryCurrent
        ))

        #expect(abs(marker.coordinate.latitude - 1.305) <= 0.000_001)
        #expect(abs(marker.coordinate.longitude - 103.81) <= 0.000_001)
    }

    @Test func testMapRectProvidesMinimumVisibleAreaForTinyRoute() throws {
        let route = route(
            id: "tiny",
            points: [makePoint(latitude: 1.30, longitude: 103.80, distance: 0)],
            style: .primary
        )

        let rect = try #require(RouteMapContent.mapRect(routes: [route]))
        let widthMeters = rect.width * MKMetersPerMapPointAtLatitude(1.30)
        let heightMeters = rect.height * MKMetersPerMapPointAtLatitude(1.30)

        #expect(abs(widthMeters - 400) <= 1)
        #expect(abs(heightMeters - 400) <= 1)
    }

    @Test func testMapRectClampsMinimumSpanAtWorldBoundaries() throws {
        let northwestRoute = route(
            id: "northwest",
            points: [makePoint(latitude: 85.051_128_78, longitude: -180, distance: 0)],
            style: .primary
        )
        let southeastRoute = route(
            id: "southeast",
            points: [makePoint(latitude: -85.051_128_78, longitude: 180, distance: 0)],
            style: .primary
        )

        assertWithinWorld(try #require(RouteMapContent.mapRect(routes: [northwestRoute])))
        assertWithinWorld(try #require(RouteMapContent.mapRect(routes: [southeastRoute])))
    }

    @Test func testThreeDModeUsesPitchedCamera() {
        #expect(RouteMapDisplayMode.twoD.cameraPitch == 0)
        #expect(RouteMapDisplayMode.threeD.cameraPitch > 45)
    }

    @Test func testCameraPlanCentersAndFramesRoute() throws {
        let route = route(
            id: "route",
            points: [
                makePoint(latitude: 1.30, longitude: 103.80, distance: 0),
                makePoint(latitude: 1.32, longitude: 103.84, distance: 1_000)
            ],
            style: .primary
        )

        let plan = try #require(RouteMapContent.cameraPlan(routes: [route]))

        #expect(abs(plan.center.latitude - 1.31) <= 0.001)
        #expect(abs(plan.center.longitude - 103.82) <= 0.001)
        #expect(plan.distance > 1_000)
    }

    /// A route's reference map has no replay, so nothing on it is current.
    @Test func testOnlyAMapWithReplayMarksTheCurrentPosition() {
        let points = (0..<3).map { makePoint(latitude: 1.3 + Double($0) / 100, longitude: 103.8, distance: Double($0) * 1_000) }
        // Styles, not titles: the titles follow the app language.
        #expect(MapReferenceView(routePoints: points).markers.map(\.style) == [.start, .finish])
        #expect(
            MapReferenceView(routePoints: points, currentPointIndex: 1).markers.map(\.style)
                == [.start, .finish, .current]
        )
    }

    /// The 2D/3D command sets the position in code, so MapKit no longer says
    /// that the user moved the map. A resize must still leave that view alone.
    @Test func testAResizeKeepsAViewTheUserChoseBeforeThe2D3DCommand() {
        var state = RouteMapFitState()
        state.didFit()
        #expect(state.refitsOnResize(positionedByUser: false))
        #expect(!state.refitsOnResize(positionedByUser: true), "the user moved the map")

        state.willSetPitch(positionedByUser: true)
        #expect(!state.refitsOnResize(positionedByUser: false))

        state.didFit()
        #expect(state.refitsOnResize(positionedByUser: false), "Fit Route shows the route again")
    }

    /// Follow Runner sets the position in code too, so after it is turned off
    /// only this state knows that the map does not show the whole route.
    @Test func testAResizeKeepsTheViewThatFollowRunnerLeft() {
        var state = RouteMapFitState()
        state.didFit()
        state.didFollowRunner()
        #expect(!state.refitsOnResize(positionedByUser: false))

        state.willSetPitch(positionedByUser: false)
        #expect(!state.refitsOnResize(positionedByUser: false), "a 2D/3D command does not fit the route")

        state.didFit()
        #expect(state.refitsOnResize(positionedByUser: false), "Fit Route shows the route again")
    }

    @Test func testAFittedMapStillRefitsAfterThe2D3DCommand() {
        var state = RouteMapFitState()
        state.didFit()
        state.willSetPitch(positionedByUser: false)
        state.willSetPitch(positionedByUser: false)
        #expect(state.refitsOnResize(positionedByUser: false))
    }

    private func route(
        id: String,
        points: [RoutePoint],
        style: RouteMapLineStyle
    ) -> RouteMapLine {
        RouteMapContent.segmentedRoutes(idPrefix: id, points: points, style: style)[0]
    }

    private func makePoint(
        latitude: Double,
        longitude: Double,
        distance: Double
    ) -> RoutePoint {
        RoutePoint(
            timestamp: Date(timeIntervalSince1970: distance),
            latitude: latitude,
            longitude: longitude,
            altitudeMeters: 10,
            distanceFromStartMeters: distance,
            elapsedSeconds: distance / 3,
            speedMetersPerSecond: 3,
            paceSecondsPerKilometer: 333,
            heartRateBPM: 140,
            cadence: 170,
            horizontalAccuracy: 5
        )
    }

    private func assertWithinWorld(
        _ rect: MKMapRect,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(rect.minX >= 0, sourceLocation: sourceLocation)
        #expect(rect.minY >= 0, sourceLocation: sourceLocation)
        #expect(rect.maxX <= MKMapSize.world.width, sourceLocation: sourceLocation)
        #expect(rect.maxY <= MKMapSize.world.height, sourceLocation: sourceLocation)
    }
}
