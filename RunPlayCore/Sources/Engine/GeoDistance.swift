import CoreLocation
internal import RunPlayEngine

/// Geographic distance and local projection for RunPlayCore.
///
/// Distance comes from Core Location, which measures on the WGS-84 ellipsoid.
/// The engine takes these distances as input (`EngineDistanceMeters`), so the
/// app and the engine measure a route the same way. Coordinate validation and
/// the local projection stay in the engine.
public enum GeoDistance {

    /// The sphere radius of the personal heatmap's Web Mercator grid, in
    /// meters. Route distances do not use it.
    public static let earthRadiusMeters: Double = EngineGeodesy.earthRadiusMeters

    /// The distance between two coordinates in meters, from
    /// `CLLocation.distance(from:)` on the WGS-84 ellipsoid.
    ///
    /// Returns 0 when either coordinate is invalid
    /// (see `isValidCoordinate(lat:lon:)`).
    public static func distanceMeters(
        fromLat lat1: Double, lon lon1: Double,
        toLat lat2: Double, lon lon2: Double
    ) -> Double {
        guard isValidCoordinate(lat: lat1, lon: lon1), isValidCoordinate(lat: lat2, lon: lon2) else {
            return 0
        }
        return CLLocation(latitude: lat2, longitude: lon2)
            .distance(from: CLLocation(latitude: lat1, longitude: lon1))
    }

    /// `distanceMeters(fromLat:lon:toLat:lon:)` in the engine's argument order.
    static func engineDistanceMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        distanceMeters(fromLat: lat1, lon: lon1, toLat: lat2, lon: lon2)
    }

    /// Whether a coordinate is finite, with latitude in -90...90 and longitude
    /// in -180...180 degrees.
    public static func isValidCoordinate(lat: Double, lon: Double) -> Bool {
        EngineGeodesy.isValidCoordinate(latitude: lat, longitude: lon)
    }

    /// Latitude and longitude as local meters (x east, z north) from a centre
    /// point, by an equirectangular approximation that suits routes under
    /// about 100 km. Shared by comparison projection, route alignment and
    /// route-group naming.
    static func latLonToMeters(
        lat: Double,
        lon: Double,
        centerLat: Double,
        centerLon: Double
    ) -> (x: Double, z: Double) {
        let local = EngineGeodesy.projectToLocalMeters(
            latitude: lat, longitude: lon, centerLatitude: centerLat, centerLongitude: centerLon
        )
        return (local.xMeters, local.zMeters)
    }
}
