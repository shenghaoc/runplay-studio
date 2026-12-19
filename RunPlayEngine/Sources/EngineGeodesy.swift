#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

package struct EngineLocalMeters: Equatable, Sendable {
    package let xMeters: Double
    package let zMeters: Double
}

package enum EngineGeodesy {
    /// The sphere radius of the personal heatmap's Web Mercator grid. Route
    /// distances do not use it: Core measures them with Core Location.
    package static let earthRadiusMeters = 6_371_000.0

    package static func isValidCoordinate(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite
            && latitude >= -90.0 && latitude <= 90.0
            && longitude >= -180.0 && longitude <= 180.0
    }

    package static func projectToLocalMeters(
        latitude: Double, longitude: Double, centerLatitude: Double, centerLongitude: Double
    ) -> EngineLocalMeters {
        let centerLatitudeRadians = degreesToRadians(centerLatitude)
        let latitudeSecondHarmonic = 559.82 * cos(2.0 * centerLatitudeRadians)
        let latitudeFourthHarmonic = 1.175 * cos(4.0 * centerLatitudeRadians)
        let metersPerDegreeLatitudeBase = 111132.92 - latitudeSecondHarmonic
        let metersPerDegreeLatitude = metersPerDegreeLatitudeBase + latitudeFourthHarmonic
        let longitudeFirstHarmonic = 111412.84 * cos(centerLatitudeRadians)
        let longitudeThirdHarmonic = 93.5 * cos(3.0 * centerLatitudeRadians)
        let metersPerDegreeLongitude = longitudeFirstHarmonic - longitudeThirdHarmonic

        // Preserve raw deltas and propagate non-finite values, as in C++.
        let xMeters = (longitude - centerLongitude) * metersPerDegreeLongitude
        let zMeters = (latitude - centerLatitude) * metersPerDegreeLatitude
        return EngineLocalMeters(xMeters: xMeters, zMeters: zMeters)
    }

    private static func degreesToRadians(_ degrees: Double) -> Double {
        degrees * .pi / 180.0
    }
}
