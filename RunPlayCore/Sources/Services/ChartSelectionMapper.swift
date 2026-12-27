import Foundation

/// Maps chart interaction positions to workout distances.
public struct ChartSelectionMapper {

    /// Map a chart x-position (in km) to a workout distance (in meters).
    ///
    /// Clamps to the workout's distance. Returns nil for a non-finite input or a
    /// negative total.
    public static func distanceForChartPosition(
        positionKm: Double,
        totalDistanceMeters: Double
    ) -> Double? {
        guard positionKm.isFinite,
              totalDistanceMeters.isFinite,
              totalDistanceMeters >= 0 else {
            return nil
        }

        let distanceMeters = positionKm * 1000

        return max(0, min(distanceMeters, totalDistanceMeters))
    }
}
