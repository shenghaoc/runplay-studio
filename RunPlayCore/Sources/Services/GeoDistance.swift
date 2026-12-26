import CoreLocation
import Synchronization

/// Geographic distance, validation, and local projection for RunPlayCore.
///
/// Distance comes from Core Location, which measures on the WGS-84 ellipsoid.
/// Route quality calls `distanceMeters(fromLat:lon:toLat:lon:)` directly. The
/// heatmap's Web Mercator grid uses `earthRadiusMeters`; the local-metre
/// projection is a literal equirectangular approximation shared by comparison
/// projection, route alignment, and route-group naming.
enum GeoDistance {

    /// The sphere radius of the personal heatmap's Web Mercator grid, in
    /// meters. Route distances do not use it.
    static let earthRadiusMeters = 6_371_000.0

    /// `CLLocation.distance(from:)` can return a wrong distance, by more than
    /// the distance itself, when calls at different latitudes run at the same
    /// time. Serialize only the call; coordinate validation stays outside the
    /// lock.
    ///
    /// The lock does not make the result depend on the coordinates alone.
    /// Core Location reuses a scale from the previous call when that call was
    /// within about 0.005 degrees of latitude, on one thread too. The largest
    /// measured difference is 8.8e-5 of a one-degree step, and about 2e-5 of
    /// a 10 km route. That is far below GPS error, so it is accepted
    /// (docs/rulings.md, "Apple frameworks first").
    private static let distanceCallLock = Mutex(())

    /// The distance between two coordinates in meters, from
    /// `CLLocation.distance(from:)` on the WGS-84 ellipsoid.
    ///
    /// Returns 0 when either coordinate is invalid
    /// (see `isValidCoordinate(lat:lon:)`).
    static func distanceMeters(
        fromLat lat1: Double, lon lon1: Double,
        toLat lat2: Double, lon lon2: Double
    ) -> Double {
        guard isValidCoordinate(lat: lat1, lon: lon1), isValidCoordinate(lat: lat2, lon: lon2) else {
            return 0
        }
        return distanceCallLock.withLock { _ in
            CLLocation(latitude: lat2, longitude: lon2)
                .distance(from: CLLocation(latitude: lat1, longitude: lon1))
        }
    }

    /// Whether a coordinate is finite, with latitude in -90...90 and longitude
    /// in -180...180 degrees.
    static func isValidCoordinate(lat: Double, lon: Double) -> Bool {
        lat.isFinite && lon.isFinite
            && lat >= -90.0 && lat <= 90.0
            && lon >= -180.0 && lon <= 180.0
    }

    /// Latitude and longitude as local meters (x east, z north) from a centre
    /// point, by an equirectangular approximation that suits routes under
    /// about 100 km. Shared by comparison projection, route alignment and
    /// route-group naming.
    ///
    /// This is a literal translation of the C++ primitive: the coefficients and
    /// operation order are the same, including
    /// `degrees * pi / 180` evaluated left to right. It does not validate,
    /// clamp, or wrap its inputs and propagates non-finite values.
    static func latLonToMeters(
        lat: Double,
        lon: Double,
        centerLat: Double,
        centerLon: Double
    ) -> (x: Double, z: Double) {
        let centerLatitudeRadians = degreesToRadians(centerLat)
        let latitudeSecondHarmonic = 559.82 * cos(2.0 * centerLatitudeRadians)
        let latitudeFourthHarmonic = 1.175 * cos(4.0 * centerLatitudeRadians)
        let metersPerDegreeLatitudeBase = 111132.92 - latitudeSecondHarmonic
        let metersPerDegreeLatitude = metersPerDegreeLatitudeBase + latitudeFourthHarmonic
        let longitudeFirstHarmonic = 111412.84 * cos(centerLatitudeRadians)
        let longitudeThirdHarmonic = 93.5 * cos(3.0 * centerLatitudeRadians)
        let metersPerDegreeLongitude = longitudeFirstHarmonic - longitudeThirdHarmonic

        // Preserve raw deltas and propagate non-finite values, as in C++.
        let xMeters = (lon - centerLon) * metersPerDegreeLongitude
        let zMeters = (lat - centerLat) * metersPerDegreeLatitude
        return (xMeters, zMeters)
    }

    private static func degreesToRadians(_ degrees: Double) -> Double {
        degrees * .pi / 180.0
    }
}
