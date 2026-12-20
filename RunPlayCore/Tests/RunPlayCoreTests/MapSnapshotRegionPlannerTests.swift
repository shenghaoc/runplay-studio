import Foundation
import MapKit
import Testing
@testable import RunPlayCore

@Suite struct MapSnapshotRegionPlannerTests {
    private let portraitSize = CGSize(width: 1_120, height: 560)

    @Test func testVeryShortRouteStillVisible() throws {
        let routes = [line(id: "short", coords: [
            (37.7749, -122.4194),
            (37.7750, -122.4193)
        ])]
        let rect = try #require(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize))
        let center = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        let mpp = MKMetersPerMapPointAtLatitude(center.latitude)
        let spanMeters = min(rect.size.width, rect.size.height) * mpp
        #expect(spanMeters >= MapSnapshotRegionPlanner.minimumSpanMeters * 0.99)
    }

    @Test func testOnePointRouteUsesMarkerAndMinimumSpan() throws {
        let coord = RouteMapCoordinate(latitude: 40.0, longitude: -74.0)!
        let routes = [RouteMapLine(id: "pt", coordinates: [coord], style: .primary)]
        let markers = [
            RouteMapMarker(id: "s", title: "Start", coordinate: coord, style: .start)
        ]
        let rect = try #require(
            MapSnapshotRegionPlanner.planMapRect(routes: routes, markers: markers, imageSize: portraitSize)
        )
        #expect(rect.size.width > 0)
        assertInsideWorld(rect)
    }

    @Test func testMultipleDisconnectedSegmentsCovered() throws {
        let routes = [
            line(id: "seg0", coords: [(37.77, -122.42), (37.771, -122.421)]),
            line(id: "seg1", coords: [(37.80, -122.40), (37.801, -122.401)])
        ]
        let rect = try #require(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize))
        for route in routes {
            for c in route.coordinates {
                let p = MKMapPoint(c.mapKitCoordinate)
                #expect(rect.contains(p), "Expected rect to contain \(c.latitude),\(c.longitude)")
            }
        }
    }

    @Test func testPortraitAspectRatioExpansion() throws {
        // Wide east-west route vs tall portrait image → height should expand.
        let routes = [line(id: "wide", coords: [
            (37.77, -122.45),
            (37.77, -122.40)
        ])]
        let rect = try #require(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize))
        let imageAspect = portraitSize.width / portraitSize.height
        let mapAspect = rect.size.width / rect.size.height
        #expect(abs(mapAspect - imageAspect) <= 0.05)
    }

    @Test func testProportionalPaddingExpandsBeyondBareBounds() throws {
        let routes = [line(id: "a", coords: [
            (37.77, -122.42),
            (37.78, -122.41)
        ])]
        let bare = try #require(RouteMapContent.mapRect(routes: routes))
        let planned = try #require(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize))
        #expect(planned.size.width > bare.size.width)
        #expect(planned.size.height > bare.size.height)
    }

    @Test func testWorldBoundClamping() {
        let huge = MKMapRect(
            x: -1_000_000,
            y: -1_000_000,
            width: MKMapSize.world.width * 3,
            height: MKMapSize.world.height * 3
        )
        let clamped = MapSnapshotRegionPlanner.clampToWorld(huge)
        assertInsideWorld(clamped)
        #expect(clamped.size.width <= MKMapSize.world.width + 1)
        #expect(clamped.size.height <= MKMapSize.world.height + 1)
    }

    @Test func testInvalidEmptyRoutesReturnNil() {
        #expect(MapSnapshotRegionPlanner.planMapRect(routes: [], imageSize: portraitSize) == nil)
        #expect(
            MapSnapshotRegionPlanner.planMapRect(
            routes: [RouteMapLine(id: "empty", coordinates: [], style: .primary)],
            imageSize: portraitSize
        ) == nil
        )
    }

    @Test func testZeroImageSizeReturnsNil() {
        let routes = [line(id: "a", coords: [(37.77, -122.42), (37.78, -122.41)])]
        #expect(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: .zero) == nil)
        #expect(
            MapSnapshotRegionPlanner.planMapRect(
            routes: routes,
            imageSize: CGSize(width: CGFloat.infinity, height: 560)
        ) == nil
        )
        #expect(
            MapSnapshotRegionPlanner.planMapRect(
            routes: routes,
            imageSize: CGSize(width: 1_120, height: CGFloat.nan)
        ) == nil
        )
    }

    @Test func testValidatedMapRectRefusesARequestWithNothingToDraw() {
        let error = #expect(throws: (any Error).self) {
            try MapSnapshotRegionPlanner.validatedMapRect(
                routes: [RouteMapLine(id: "empty", coordinates: [], style: .primary)],
                markers: [],
                imageSize: portraitSize
            )
        }
        if let error {
            #expect((error as? WorkoutMapSnapshotError) == .emptyRoute)
        }
    }

    @Test func testValidatedMapRectRefusesAnInvalidImageSize() {
        let routes = [line(id: "a", coords: [(37.77, -122.42), (37.78, -122.41)])]
        for size in [CGSize.zero, CGSize(width: CGFloat.infinity, height: 560)] {
            let error = #expect(throws: (any Error).self) {
                try MapSnapshotRegionPlanner.validatedMapRect(
                    routes: routes,
                    markers: [],
                    imageSize: size
                )
            }
            if let error {
                #expect((error as? WorkoutMapSnapshotError) == .invalidRegion, "\(size)")
            }
        }
    }

    @Test func testValidatedMapRectMatchesThePlannedRect() throws {
        let routes = [line(id: "a", coords: [(37.77, -122.42), (37.78, -122.41)])]
        let planned = try #require(MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize))
        let validated = try MapSnapshotRegionPlanner.validatedMapRect(
            routes: routes,
            markers: [],
            imageSize: portraitSize
        )
        #expect(validated.origin.x == planned.origin.x)
        #expect(validated.origin.y == planned.origin.y)
        #expect(validated.size.width == planned.size.width)
        #expect(validated.size.height == planned.size.height)
    }

    @Test func testAntimeridianConservativeBehavior() {
        // Coordinates on both sides of the dateline — planner should still return a finite rect.
        let routes = [line(id: "anti", coords: [
            (1.0, 179.5),
            (1.1, -179.5)
        ])]
        let rect = MapSnapshotRegionPlanner.planMapRect(routes: routes, imageSize: portraitSize)
        #expect(rect != nil)
        if let rect {
            assertInsideWorld(rect)
            #expect(!rect.isNull)
        }
    }

    // MARK: - Helpers

    private func line(id: String, coords: [(Double, Double)]) -> RouteMapLine {
        RouteMapLine(
            id: id,
            coordinates: coords.compactMap { RouteMapCoordinate(latitude: $0.0, longitude: $0.1) },
            style: .primary
        )
    }

    private func assertInsideWorld(_ rect: MKMapRect, sourceLocation: SourceLocation = #_sourceLocation) {
        let world = MKMapRect.world
        #expect(rect.origin.x >= world.origin.x - 1, sourceLocation: sourceLocation)
        #expect(rect.origin.y >= world.origin.y - 1, sourceLocation: sourceLocation)
        #expect(rect.maxX <= world.maxX + 1, sourceLocation: sourceLocation)
        #expect(rect.maxY <= world.maxY + 1, sourceLocation: sourceLocation)
    }
}
