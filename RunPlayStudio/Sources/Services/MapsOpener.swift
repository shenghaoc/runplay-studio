import CoreLocation
import MapKit
import RunPlayCore

/// Shows one point of a run in Apple Maps. This hands the point's location to
/// Maps, so it runs only on the user's click.
struct MapsOpener {
    /// Starts Maps. A test takes the item instead.
    var open: (MKMapItem) -> Void = { $0.openInMaps() }

    /// The place is named by its distance along the run, never by the run.
    func show(_ point: RoutePoint) {
        let item = MKMapItem(
            location: CLLocation(latitude: point.latitude, longitude: point.longitude),
            address: nil
        )
        let distance = DisplayFormatter.formatDistanceKm(point.distanceFromStartMeters)
        item.name = studioLocalized("Replay position at \(distance)")
        open(item)
    }
}
