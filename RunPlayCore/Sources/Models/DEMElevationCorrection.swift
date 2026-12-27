import Foundation

// MARK: - Recorded altitude sensor

/// What a workout's source file says about the sensor behind its recorded
/// altitude. It decides whether DEM elevation may replace recorded altitude:
/// barometric altitude outranks DEM, and DEM outranks every other recorded
/// altitude.
public enum RecordedAltitudeSensor: String, Hashable, Sendable, Codable {
    /// The source declares an onboard barometric altimeter. Only FIT carries
    /// this evidence: a `device_info` message whose `source_type` is local and
    /// whose `device_type` is barometer (see `FITAltitudeSensorEvidence`).
    case barometric
    /// The source does not say. Recorded altitude may be GPS-derived,
    /// barometric, or already corrected by another service; DEM elevation
    /// replaces it wherever a tile covers the point.
    case unknown
}

// MARK: - DEM tiles

/// One XYZ tile of a DEM tile folder at its tile set's zoom. `y` counts from
/// the north edge, as `z/x/y` tile folders do (not TMS). Ordered by (y, x).
public struct DEMTileKey: Hashable, Comparable, Codable, Sendable {
    public let x: Int
    public let y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    public static func < (lhs: DEMTileKey, rhs: DEMTileKey) -> Bool {
        lhs.y != rhs.y ? lhs.y < rhs.y : lhs.x < rhs.x
    }
}

/// The tiles a DEM correction read: which folder, at which zoom and tile size.
/// A correction made with a different identity than the current settings is
/// stale.
public struct DEMTileSetIdentity: Hashable, Codable, Sendable {
    /// Minted when the user chooses a folder; never a path.
    public let folderID: UUID
    public let zoom: Int
    public let tileSize: Int

    public init(folderID: UUID, zoom: Int, tileSize: Int) {
        self.folderID = folderID
        self.zoom = zoom
        self.tileSize = tileSize
    }
}

// MARK: - Coverage

/// Point and tile counts from one DEM correction pass.
///
/// Every point gets exactly one sampling status, so the five status counts sum
/// to `pointCount`; every sampled point is used exactly one way, so the three
/// usage counts sum to `sampledPointCount`.
public struct DEMElevationCoverage: Hashable, Sendable {
    public var pointCount = 0

    // Sampling status
    public var sampledPointCount = 0
    public var missingTilePointCount = 0
    public var implausibleHeightPointCount = 0
    public var invalidCoordinatePointCount = 0
    public var outsideProjectionPointCount = 0

    // How sampled points were used
    /// DEM elevation replaced a recorded altitude whose sensor is unknown.
    public var replacedRecordedPointCount = 0
    /// DEM elevation filled a point that had no recorded altitude.
    public var filledMissingPointCount = 0
    /// Recorded barometric altitude outranked the DEM sample.
    public var keptBarometricPointCount = 0

    // Tiles
    public var plannedTileCount = 0
    public var loadedTileCount = 0
    /// Planned tiles whose file exists but could not be read or decoded.
    public var unreadableTileCount = 0

    public init() {}

    /// Points that carry DEM elevation after the pass.
    public var appliedPointCount: Int {
        replacedRecordedPointCount + filledMissingPointCount
    }

    /// Planned tiles the folder does not have.
    public var missingTileCount: Int {
        max(0, plannedTileCount - loadedTileCount - unreadableTileCount)
    }

    /// Points a tile could cover: every point with a coordinate inside the
    /// Web Mercator projection.
    public var coverablePointCount: Int {
        sampledPointCount + missingTilePointCount + implausibleHeightPointCount
    }

    /// Share of coverable points that a present tile gave a plausible height
    /// for, in 0...1; `nil` when no point was coverable.
    public var tileCoverageFraction: Double? {
        guard coverablePointCount > 0 else { return nil }
        return Double(sampledPointCount) / Double(coverablePointCount)
    }
}

extension DEMElevationCoverage: Codable {}

// MARK: - Correction record

/// The outcome of the last DEM elevation correction of one workout.
///
/// Stored on the workout snapshot beside the per-point
/// `RoutePoint.demAltitudeMeters` values it describes. `nil` on a workout means
/// it was never corrected.
public struct DEMElevationCorrection: Hashable, Sendable, Codable {
    public enum Outcome: Hashable, Sendable, Codable {
        /// DEM elevation was written wherever a present tile covered a point
        /// and precedence allowed it (possibly nowhere, when recorded
        /// barometric altitude outranked every sample).
        case applied
        /// No point was covered by a present, plausible tile; recorded
        /// altitude is used everywhere.
        case noCoverage
        /// The route needs more tiles than one pass may decode at this zoom;
        /// recorded altitude is used everywhere.
        case tileBudgetExceeded(minimumRequiredTileCount: Int, tileBudget: Int)
        /// The user chose recorded elevation for this workout; library passes
        /// leave it alone.
        case optedOut
    }

    /// At most this many missing and unreadable tiles are listed; the counts
    /// in `coverage` are always complete.
    public static let listedTileLimit = 16

    public var outcome: Outcome
    /// The tiles used. `nil` only for `.optedOut`.
    public var tileSet: DEMTileSetIdentity?
    public var correctedAt: Date
    public var coverage: DEMElevationCoverage
    /// The first planned tiles the folder does not have, ascending by (y, x).
    public var missingTiles: [DEMTileKey]
    /// The first planned tiles whose file could not be read, ascending by (y, x).
    public var unreadableTiles: [DEMTileKey]

    public init(
        outcome: Outcome,
        tileSet: DEMTileSetIdentity?,
        correctedAt: Date,
        coverage: DEMElevationCoverage = DEMElevationCoverage(),
        missingTiles: [DEMTileKey] = [],
        unreadableTiles: [DEMTileKey] = []
    ) {
        self.outcome = outcome
        self.tileSet = tileSet
        self.correctedAt = correctedAt
        self.coverage = coverage
        self.missingTiles = Array(missingTiles.sorted().prefix(Self.listedTileLimit))
        self.unreadableTiles = Array(unreadableTiles.sorted().prefix(Self.listedTileLimit))
    }

    /// Whether a library pass with `tileSet` could change this workout.
    ///
    /// Opted-out workouts are never touched. A different tile set always
    /// warrants a pass. With the same tile set, a pass is worthwhile only when
    /// some point lacked a tile or a tile could not be read, because tiles may
    /// have been added or repaired since; a fully covered workout, or one
    /// whose route exceeds the budget at this tile set, would not change.
    public func shouldRecorrect(with tileSet: DEMTileSetIdentity) -> Bool {
        switch outcome {
        case .optedOut:
            return false
        case .tileBudgetExceeded:
            return self.tileSet != tileSet
        case .applied, .noCoverage:
            return self.tileSet != tileSet
                || coverage.missingTilePointCount > 0
                || coverage.unreadableTileCount > 0
        }
    }
}

extension DEMElevationCorrection.Outcome {
    /// The outcome's name in exports.
    var name: String {
        switch self {
        case .applied: "applied"
        case .noCoverage: "noCoverage"
        case .tileBudgetExceeded: "tileBudgetExceeded"
        case .optedOut: "optedOut"
        }
    }
}
