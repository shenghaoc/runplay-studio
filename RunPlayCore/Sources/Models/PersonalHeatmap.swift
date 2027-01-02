import Foundation

// MARK: - Date filter

/// Explicit, deterministic date filter for personal heatmap aggregation.
///
/// Resolve relative ranges (last N days, calendar year) once at the Studio
/// boundary by injecting `now` and a calendar; the filter never calls `Date()`.
public enum PersonalHeatmapDateFilter: Hashable, Sendable, Codable {
    /// Include every workout with usable route data, including undated ones.
    case allTime
    /// Inclusive closed range on the workout start instant (`start <= t <= end`).
    case range(start: Date, end: Date)

    public static func lastDays(_ days: Int, now: Date, calendar: Calendar) -> PersonalHeatmapDateFilter {
        let clampedDays = max(1, days)
        let end = now
        let start = calendar.date(byAdding: .day, value: -clampedDays, to: now) ?? now.addingTimeInterval(TimeInterval(-clampedDays * 86_400))
        return .range(start: start, end: end)
    }

    public static func currentCalendarYear(now: Date, calendar: Calendar) -> PersonalHeatmapDateFilter {
        let start = calendar.dateInterval(of: .year, for: now)?.start ?? now
        return .range(start: start, end: now)
    }
}

// MARK: - Resolution

/// User-facing cell-size presets in metres (Web Mercator projected).
public enum PersonalHeatmapResolution: String, CaseIterable, Hashable, Sendable, Codable {
    case fine
    case standard
    case broad

    /// Nominal cell edge length in metres.
    public var cellSizeMeters: Double {
        switch self {
        case .fine: return 25
        case .standard: return 50
        case .broad: return 100
        }
    }

    public var displayName: String {
        switch self {
        case .fine: return coreLocalized("Fine")
        case .standard: return coreLocalized("Standard")
        case .broad: return coreLocalized("Broad")
        }
    }

    public var helpText: String {
        coreLocalized("\(displayName) (\(Int(cellSizeMeters)) m cells)")
    }
}

// MARK: - Configuration

/// Immutable request configuration for heatmap aggregation.
public struct PersonalHeatmapConfiguration: Hashable, Sendable, Codable {
    /// Default rendered-cell budget. SwiftUI `MapPolygon` counts above this
    /// degrade interactivity; the builder coarsens resolution instead of
    /// dropping cells at random.
    public static let defaultMaximumRenderedCellCount = 5_000

    public var dateFilter: PersonalHeatmapDateFilter
    /// Requested cell edge length in metres. Must be finite and positive.
    public var cellSizeMeters: Double
    /// Minimum distinct-workout count for a cell to be rendered.
    public var minimumWorkoutCount: Int
    /// Hard cap on rendered cells; triggers adaptive coarsening when exceeded.
    public var maximumRenderedCellCount: Int
    /// Maximum projected length of a single interval (metres). Longer jumps
    /// are treated as malformed and skipped rather than rasterized.
    public var maximumIntervalMeters: Double

    public init(
        dateFilter: PersonalHeatmapDateFilter = .allTime,
        cellSizeMeters: Double = PersonalHeatmapResolution.standard.cellSizeMeters,
        minimumWorkoutCount: Int = 1,
        maximumRenderedCellCount: Int = PersonalHeatmapConfiguration.defaultMaximumRenderedCellCount,
        maximumIntervalMeters: Double = 50_000
    ) {
        precondition(cellSizeMeters.isFinite && cellSizeMeters > 0, "cellSizeMeters must be finite and positive")
        precondition(minimumWorkoutCount >= 1, "minimumWorkoutCount must be at least 1")
        precondition(maximumRenderedCellCount >= 1, "maximumRenderedCellCount must be at least 1")
        precondition(maximumIntervalMeters.isFinite && maximumIntervalMeters > 0, "maximumIntervalMeters must be finite and positive")

        self.dateFilter = dateFilter
        self.cellSizeMeters = cellSizeMeters
        self.minimumWorkoutCount = minimumWorkoutCount
        self.maximumRenderedCellCount = maximumRenderedCellCount
        self.maximumIntervalMeters = maximumIntervalMeters
    }
}

// MARK: - Cell identity and geometry

/// Stable grid cell identity. Coordinates are Web Mercator cell indexes.
///
/// Negative indexes are valid in the western and southern hemispheres.
/// Identity is not UUID-based so the same geographic cell is stable across
/// launches for a given cell size.
public struct PersonalHeatmapCellID: Hashable, Codable, Sendable, Comparable {
    public let x: Int64
    public let y: Int64

    public init(x: Int64, y: Int64) {
        self.x = x
        self.y = y
    }

    @inline(__always)
    private static func mixedHashWord(x: Int64, y: Int64) -> UInt64 {
        let xBits = UInt64(bitPattern: x)
        let yBits = UInt64(bitPattern: y)
        var mixed = xBits &* 0x9E37_79B1_85EB_CA87
        mixed ^= yBits &* 0xC2B2_AE3D_27D4_EB4F
        mixed ^= mixed >> 29
        mixed &*= 0x1656_67B1_9E37_79F9
        mixed ^= mixed >> 32
        return mixed
    }

    @inline(__always)
    public func hash(into hasher: inout Hasher) {
        hasher.combine(Self.mixedHashWord(x: x, y: y))
    }

    public static func < (lhs: PersonalHeatmapCellID, rhs: PersonalHeatmapCellID) -> Bool {
        if lhs.y != rhs.y { return lhs.y < rhs.y }
        return lhs.x < rhs.x
    }
}

/// Geographic bounds of one heatmap cell (axis-aligned lat/lon rectangle).
public struct PersonalHeatmapCellBounds: Hashable, Sendable, Codable {
    public let minLatitude: Double
    public let maxLatitude: Double
    public let minLongitude: Double
    public let maxLongitude: Double

    public init(minLatitude: Double, maxLatitude: Double, minLongitude: Double, maxLongitude: Double) {
        self.minLatitude = minLatitude
        self.maxLatitude = maxLatitude
        self.minLongitude = minLongitude
        self.maxLongitude = maxLongitude
    }

    /// Corner coordinates in counter-clockwise order starting at SW, closed for polygons.
    public var polygonCoordinates: [(latitude: Double, longitude: Double)] {
        [
            (minLatitude, minLongitude),
            (minLatitude, maxLongitude),
            (maxLatitude, maxLongitude),
            (maxLatitude, minLongitude),
            (minLatitude, minLongitude)
        ]
    }
}

/// One aggregated heatmap cell. Intensity is derived from distinct-workout count.
public struct PersonalHeatmapCell: Identifiable, Hashable, Sendable, Codable {
    public let id: PersonalHeatmapCellID
    /// Number of distinct included workouts whose route traverses this cell.
    public let workoutCount: Int
    /// Visual intensity in `0...1` from log1p normalization against max count.
    public let normalizedIntensity: Double
    public let bounds: PersonalHeatmapCellBounds

    public init(
        id: PersonalHeatmapCellID,
        workoutCount: Int,
        normalizedIntensity: Double,
        bounds: PersonalHeatmapCellBounds
    ) {
        self.id = id
        self.workoutCount = workoutCount
        self.normalizedIntensity = normalizedIntensity
        self.bounds = bounds
    }

    /// The intensity of a cell that `workoutCount` workouts cross, on a map
    /// where no cell has more than `maximumOverlap`. The map and its legend
    /// both use it.
    public static func intensity(workoutCount: Int, maximumOverlap: Int) -> Double {
        guard maximumOverlap > 0 else { return 0 }
        return min(max(log1p(Double(workoutCount)) / log1p(Double(maximumOverlap)), 0), 1)
    }
}

// MARK: - Statistics

/// User-facing statistics for a completed heatmap build.
public struct PersonalHeatmapStatistics: Hashable, Sendable, Codable {
    /// Workouts that passed date filter and contributed at least one cell.
    public let includedWorkoutCount: Int
    /// Sum of included workouts' summary distances (not cell-derived).
    public let totalDistanceMeters: Double
    /// Highest distinct-workout count among *aggregated* cells (before min-repeat filter).
    public let maximumOverlap: Int
    /// Cell size requested by the user.
    public let requestedCellSizeMeters: Double
    /// Cell size actually used after adaptive coarsening (if any).
    public let effectiveCellSizeMeters: Double
    /// True when adaptive coarsening increased the cell size.
    public let resolutionWasAdjusted: Bool
    /// Number of workouts excluded solely because they lacked a trustworthy date.
    public let excludedUndatedWorkoutCount: Int
    /// Number of workouts excluded because they had no usable route geometry.
    public let excludedNoRouteWorkoutCount: Int

    public init(
        includedWorkoutCount: Int,
        totalDistanceMeters: Double,
        maximumOverlap: Int,
        requestedCellSizeMeters: Double,
        effectiveCellSizeMeters: Double,
        resolutionWasAdjusted: Bool,
        excludedUndatedWorkoutCount: Int,
        excludedNoRouteWorkoutCount: Int
    ) {
        self.includedWorkoutCount = includedWorkoutCount
        self.totalDistanceMeters = totalDistanceMeters
        self.maximumOverlap = maximumOverlap
        self.requestedCellSizeMeters = requestedCellSizeMeters
        self.effectiveCellSizeMeters = effectiveCellSizeMeters
        self.resolutionWasAdjusted = resolutionWasAdjusted
        self.excludedUndatedWorkoutCount = excludedUndatedWorkoutCount
        self.excludedNoRouteWorkoutCount = excludedNoRouteWorkoutCount
    }
}

// MARK: - Snapshot

/// Immutable result of a heatmap aggregation. Derived and not persisted.
public struct PersonalHeatmapSnapshot: Hashable, Sendable, Codable {
    /// Rendered cells after minimum-repeat filtering, sorted by cell ID.
    public let cells: [PersonalHeatmapCell]
    public let statistics: PersonalHeatmapStatistics
    /// Configuration that produced this snapshot, with the effective cell size,
    /// which may differ from the requested one.
    public let configuration: PersonalHeatmapConfiguration

    public init(
        cells: [PersonalHeatmapCell],
        statistics: PersonalHeatmapStatistics,
        configuration: PersonalHeatmapConfiguration
    ) {
        self.cells = cells
        self.statistics = statistics
        self.configuration = configuration
    }

    public static func empty(configuration: PersonalHeatmapConfiguration) -> PersonalHeatmapSnapshot {
        PersonalHeatmapSnapshot(
            cells: [],
            statistics: PersonalHeatmapStatistics(
                includedWorkoutCount: 0,
                totalDistanceMeters: 0,
                maximumOverlap: 0,
                requestedCellSizeMeters: configuration.cellSizeMeters,
                effectiveCellSizeMeters: configuration.cellSizeMeters,
                resolutionWasAdjusted: false,
                excludedUndatedWorkoutCount: 0,
                excludedNoRouteWorkoutCount: 0
            ),
            configuration: configuration
        )
    }
}
