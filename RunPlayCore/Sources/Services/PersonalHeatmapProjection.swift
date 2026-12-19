import Foundation

/// Geographic bounds of personal heatmap grid cells.
///
/// The engine's `PersonalHeatmapCoverage` projects route points to Web
/// Mercator metres on the spherical Earth radius `GeoDistance.earthRadiusMeters`
/// and assigns them to fixed-size cells. This type maps a cell back to
/// latitude and longitude for display.
///
/// ## Projection notes
///
/// **Distortion:** Cell edges are equal in projected metres, not geodesic
/// metres. Near the equator this is nearly isotropic; at higher latitudes the
/// same projected cell covers less true east–west ground distance. The heatmap
/// is for local running-scale visualization, not survey-grade GIS.
///
/// Latitude is clamped to the valid Web Mercator range (~±85.05112878°) so
/// polar singularities never produce infinite projected Y. Longitude is
/// normalized to (−180, 180].
public enum PersonalHeatmapProjection {

    /// Maximum absolute latitude accepted by Web Mercator (degrees).
    static let maxLatitudeDegrees: Double = 85.051_128_78

    /// Projected half-world width in metres (`π * R`).
    public static var halfWorldMeters: Double {
        .pi * GeoDistance.earthRadiusMeters
    }

    // MARK: - Coordinate normalization

    /// Clamp latitude into the Web Mercator valid range.
    static func clampLatitude(_ latitude: Double) -> Double {
        min(max(latitude, -maxLatitudeDegrees), maxLatitudeDegrees)
    }

    /// Normalize longitude into (−180, 180].
    static func normalizeLongitude(_ longitude: Double) -> Double {
        guard longitude.isFinite else { return longitude }
        var lon = longitude.truncatingRemainder(dividingBy: 360)
        if lon <= -180 {
            lon += 360
        } else if lon > 180 {
            lon -= 360
        }
        return lon
    }

    // MARK: - Inverse projection

    /// Inverse-project Web Mercator metres to WGS84 degrees.
    static func unproject(x: Double, y: Double) -> (latitude: Double, longitude: Double)? {
        guard x.isFinite, y.isFinite else { return nil }
        let r = GeoDistance.earthRadiusMeters
        let lonRad = x / r
        let latRad = 2 * atan(exp(y / r)) - .pi / 2
        let latitude = latRad * 180 / .pi
        let longitude = normalizeLongitude(lonRad * 180 / .pi)
        guard latitude.isFinite, longitude.isFinite else { return nil }
        return (clampLatitude(latitude), longitude)
    }

    // MARK: - Grid cells

    /// Geographic bounds of a cell identified by grid indexes.
    public static func cellBounds(
        id: PersonalHeatmapCellID,
        cellSizeMeters: Double
    ) -> PersonalHeatmapCellBounds? {
        guard cellSizeMeters.isFinite, cellSizeMeters > 0 else { return nil }

        let minX = Double(id.x) * cellSizeMeters
        let maxX = Double(id.x + 1) * cellSizeMeters
        let minY = Double(id.y) * cellSizeMeters
        let maxY = Double(id.y + 1) * cellSizeMeters

        guard let sw = unproject(x: minX, y: minY),
              let ne = unproject(x: maxX, y: maxY) else {
            return nil
        }

        return PersonalHeatmapCellBounds(
            minLatitude: min(sw.latitude, ne.latitude),
            maxLatitude: max(sw.latitude, ne.latitude),
            minLongitude: min(sw.longitude, ne.longitude),
            maxLongitude: max(sw.longitude, ne.longitude)
        )
    }
}
