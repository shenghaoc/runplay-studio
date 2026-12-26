import Foundation
import MapKit
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The opener is tested through its closure: no test here starts Maps.
@Suite struct MapsOpenerTests {
    /// Maps gets the point and its distance along the run, and nothing else.
    @Test func testMapsGetsThePointNamedByItsDistance() throws {
        var opened: [MKMapItem] = []
        let opener = MapsOpener(open: { opened.append($0) })

        opener.show(RoutePoint(
            timestamp: Date(timeIntervalSince1970: 1_000_000),
            latitude: 37.77,
            longitude: -122.42,
            distanceFromStartMeters: 5_200,
            elapsedSeconds: 1_500
        ))

        let item = try #require(opened.first)
        #expect(opened.count == 1)
        #expect(item.location.coordinate.latitude == 37.77)
        #expect(item.location.coordinate.longitude == -122.42)
        #expect(item.name == "Replay position at \(DisplayFormatter.formatDistanceKm(5_200))")
        #expect(item.address == nil)
        #expect(item.url == nil)
    }
}
