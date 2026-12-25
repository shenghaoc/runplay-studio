import Foundation

/// Finds the place of a photo on a run's route.
///
/// A photo whose GPS position is near the route goes to that part of the
/// route. Without one, a photo taken during the run goes to where the runner
/// was at that time. A photo that fits neither is not placed: the placer
/// never guesses.
public enum RunPhotoPlacer {
    /// How far from the route a photo's position can be and still belong to
    /// it. Phone positions are usually within a few tens of meters, and a
    /// photo is often taken a few steps off the path.
    public static let maximumDistanceFromRouteMeters = 75.0

    /// Why a photo has no place on the route.
    public enum Failure: Hashable, Sendable {
        /// The photo has no GPS position and no capture time.
        case noLocationOrTime
        /// The position is far from the route, and the photo has no usable
        /// capture time.
        case farFromRoute
        /// The photo was not taken during the run, and has no GPS position.
        case outsideRunTime
        /// The position is far from the route and the capture time is not
        /// within the run.
        case farFromRouteAndOutsideRunTime
        /// The capture time has no time zone, and the run does not say which
        /// UTC offset it was recorded with.
        case timeZoneUnknown
        /// The run has no route.
        case noRoute
    }

    public enum Result: Hashable, Sendable {
        case placed(RunPhotoPlacement, captureDate: Date?)
        case notPlaced(Failure)
    }

    public static func place(
        _ metadata: RunPhotoMetadata,
        on routePoints: [RoutePoint],
        recordedUTCOffsetSeconds: Int?
    ) -> Result {
        guard !routePoints.isEmpty else { return .notPlaced(.noRoute) }
        let captureDate = metadata.captureTime?.date(recordedUTCOffsetSeconds: recordedUTCOffsetSeconds)
        let timeIndex = captureDate.flatMap { index(at: $0, in: routePoints) }

        if let coordinate = metadata.coordinate,
           let index = nearestIndex(to: coordinate, in: routePoints, preferring: timeIndex) {
            return .placed(placement(at: index, in: routePoints, basis: .location), captureDate: captureDate)
        }
        if let timeIndex {
            return .placed(placement(at: timeIndex, in: routePoints, basis: .time), captureDate: captureDate)
        }
        return .notPlaced(failure(for: metadata, captureDate: captureDate))
    }

    private static func failure(for metadata: RunPhotoMetadata, captureDate: Date?) -> Failure {
        let hasCoordinate = metadata.coordinate != nil
        guard metadata.captureTime != nil else {
            return hasCoordinate ? .farFromRoute : .noLocationOrTime
        }
        guard captureDate != nil else {
            return hasCoordinate ? .farFromRoute : .timeZoneUnknown
        }
        return hasCoordinate ? .farFromRouteAndOutsideRunTime : .outsideRunTime
    }

    private static func placement(
        at index: Int, in routePoints: [RoutePoint], basis: RunPhotoPlacement.Basis
    ) -> RunPhotoPlacement {
        let point = routePoints[index]
        return RunPhotoPlacement(
            distanceFromStartMeters: point.distanceFromStartMeters,
            latitude: point.latitude,
            longitude: point.longitude,
            basis: basis
        )
    }

    /// The route point recorded nearest to `date`, or nil when the run was
    /// not in progress then.
    static func index(at date: Date, in routePoints: [RoutePoint]) -> Int? {
        guard let first = routePoints.first, let last = routePoints.last,
              date >= first.timestamp, date <= last.timestamp
        else { return nil }
        // The first point recorded at or after `date`.
        var low = 0
        var high = routePoints.count - 1
        while low < high {
            let middle = (low + high) / 2
            if routePoints[middle].timestamp < date {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low > 0 else { return low }
        let before = date.timeIntervalSince(routePoints[low - 1].timestamp)
        let after = routePoints[low].timestamp.timeIntervalSince(date)
        return before <= after ? low - 1 : low
    }

    /// The route point nearest to `coordinate`, if it is near enough.
    ///
    /// A route can pass one place several times. When the capture time says
    /// where the runner was (`timeIndex`) and that point is also near the
    /// photo, it wins over a nearer point of another lap.
    static func nearestIndex(
        to coordinate: RunPhotoMetadata.Coordinate,
        in routePoints: [RoutePoint],
        preferring timeIndex: Int?
    ) -> Int? {
        guard GeoDistance.isValidCoordinate(lat: coordinate.latitude, lon: coordinate.longitude) else {
            return nil
        }
        func distance(to point: RoutePoint) -> Double {
            GeoDistance.distanceMeters(
                fromLat: coordinate.latitude, lon: coordinate.longitude,
                toLat: point.latitude, lon: point.longitude
            )
        }
        if let timeIndex, distance(to: routePoints[timeIndex]) <= maximumDistanceFromRouteMeters {
            return timeIndex
        }
        // A cheap bound first: a point further away than the limit in
        // latitude alone cannot be near enough.
        let latitudeLimit = maximumDistanceFromRouteMeters / 110_000
        var best: (index: Int, distance: Double)?
        for (index, point) in routePoints.enumerated()
        where abs(point.latitude - coordinate.latitude) <= latitudeLimit {
            let candidate = distance(to: point)
            if candidate <= maximumDistanceFromRouteMeters, candidate < (best?.distance ?? .infinity) {
                best = (index, candidate)
            }
        }
        return best?.index
    }
}
