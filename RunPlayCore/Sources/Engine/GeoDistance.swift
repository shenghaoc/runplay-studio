internal import RunPlayEngine

/// Geographic distance and local projection for RunPlayCore.
///
/// A thin adapter over the engine's `EngineGeodesy`, so the app and the engine
/// share one haversine and one local projection, with identical results.
public enum GeoDistance {

    /// Earth's approximate spherical mean radius in meters.
    public static let earthRadiusMeters: Double = EngineGeodesy.earthRadiusMeters

    /// The great-circle distance between two coordinates in meters, by the
    /// haversine formula on a sphere of `earthRadiusMeters`.
    ///
    /// Returns 0 when either coordinate is invalid
    /// (see `isValidCoordinate(lat:lon:)`).
    public static func distanceMeters(
        fromLat lat1: Double, lon lon1: Double,
        toLat lat2: Double, lon lon2: Double
    ) -> Double {
        EngineGeodesy.distanceMeters(
            latitude1: lat1, longitude1: lon1, latitude2: lat2, longitude2: lon2
        )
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
