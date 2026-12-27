import Foundation

// MARK: - Sort

/// Deterministic library sort modes for All Runs.
public enum WorkoutLibrarySort: String, CaseIterable, Codable, Hashable, Sendable {
    case dateNewest
    case dateOldest
    case nameAZ
    case nameZA
    case distanceLongest
    case distanceShortest
    case paceFastest
    case paceSlowest
    case elapsedLongest
    case elapsedShortest
    case libraryOrder

    public var displayName: String {
        switch self {
        case .dateNewest: return coreLocalized("Date — Newest First")
        case .dateOldest: return coreLocalized("Date — Oldest First")
        case .nameAZ: return coreLocalized("Name — A to Z")
        case .nameZA: return coreLocalized("Name — Z to A")
        case .distanceLongest: return coreLocalized("Distance — Longest First")
        case .distanceShortest: return coreLocalized("Distance — Shortest First")
        case .paceFastest: return coreLocalized("Active Pace — Fastest First")
        case .paceSlowest: return coreLocalized("Active Pace — Slowest First")
        case .elapsedLongest: return coreLocalized("Elapsed Time — Longest First")
        case .elapsedShortest: return coreLocalized("Elapsed Time — Shortest First")
        case .libraryOrder: return coreLocalized("Library Order")
        }
    }
}

// MARK: - Date filter

public enum WorkoutLibraryDateFilter: Hashable, Sendable, Codable {
    case allTime
    case last30Days
    case last90Days
    case currentCalendarYear
    /// From the start of the `start` day to the end of the `end` day, or with
    /// no end.
    case custom(start: Date, end: Date?)

    public var displayName: String {
        switch self {
        case .allTime: return coreLocalized("All Time")
        case .last30Days: return coreLocalized("Last 30 Days")
        case .last90Days: return coreLocalized("Last 90 Days")
        case .currentCalendarYear: return coreLocalized("Current Calendar Year")
        case .custom: return coreLocalized("Custom Date Range")
        }
    }
}

// MARK: - Favourite filter

public enum WorkoutLibraryFavoriteFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case favoritesOnly

    public var displayName: String {
        switch self {
        case .all: return coreLocalized("All Workouts")
        case .favoritesOnly: return coreLocalized("Favourites Only")
        }
    }
}

// MARK: - Source filter

/// Route-file format filter. Strava is searchable as a provider, not a source chip.
public enum WorkoutLibrarySourceFilter: String, CaseIterable, Codable, Hashable, Sendable {
    case all
    case gpx
    case tcx
    case fit
    case json

    public var displayName: String {
        switch self {
        case .all: return coreLocalized("All Sources")
        case .gpx: return "GPX"
        case .tcx: return "TCX"
        case .fit: return "FIT"
        case .json: return "JSON"
        }
    }

    public var matchingSource: WorkoutSource? {
        switch self {
        case .all: return nil
        case .gpx: return .gpx
        case .tcx: return .tcx
        case .fit: return .fit
        case .json: return .json
        }
    }
}

// MARK: - Data filters

public struct WorkoutLibraryDataFilters: Hashable, Sendable, Codable {
    public var requiresHeartRate: Bool
    public var requiresCorrectedElevation: Bool
    public var requiresRecordedLaps: Bool

    public init(
        requiresHeartRate: Bool = false,
        requiresCorrectedElevation: Bool = false,
        requiresRecordedLaps: Bool = false
    ) {
        self.requiresHeartRate = requiresHeartRate
        self.requiresCorrectedElevation = requiresCorrectedElevation
        self.requiresRecordedLaps = requiresRecordedLaps
    }

    public static let none = WorkoutLibraryDataFilters()

    public var isActive: Bool {
        requiresHeartRate || requiresCorrectedElevation || requiresRecordedLaps
    }

    public var activeCount: Int {
        [requiresHeartRate, requiresCorrectedElevation, requiresRecordedLaps]
            .filter { $0 }
            .count
    }
}

// MARK: - Tag filters

/// Whether selected tags require any-of or all-of matching.
public enum WorkoutLibraryTagMatchMode: String, Codable, Hashable, Sendable {
    case any
    case all
}

/// Tag restriction combined with other library filters via AND.
public enum WorkoutLibraryTagFilter: Hashable, Sendable, Codable {
    /// No tag restriction.
    case anyTags
    /// Workouts with zero assigned tags.
    case untaggedOnly
    /// Workouts matching the selected tag IDs.
    ///
    /// An empty `tagIDs` set behaves as ``anyTags`` (no restriction).
    case selected(tagIDs: Set<UUID>, match: WorkoutLibraryTagMatchMode)

    public static let `default` = WorkoutLibraryTagFilter.anyTags

    public var isActive: Bool {
        switch self {
        case .anyTags:
            return false
        case .untaggedOnly:
            return true
        case .selected(let tagIDs, _):
            return !tagIDs.isEmpty
        }
    }

    public var activeFilterCount: Int {
        isActive ? 1 : 0
    }
}

// MARK: - Route filter

/// Route-group restriction combined with other library filters via AND.
public enum WorkoutLibraryRouteFilter: Hashable, Sendable, Codable {
    /// No route restriction.
    case anyRoute
    /// Workouts not currently on any route (pending assignment or
    /// deliberately ungrouped).
    case ungroupedOnly
    /// Workouts belonging to the selected route group.
    case group(UUID)

    public static let `default` = WorkoutLibraryRouteFilter.anyRoute

    public var isActive: Bool {
        switch self {
        case .anyRoute:
            return false
        case .ungroupedOnly, .group:
            return true
        }
    }

    public var activeFilterCount: Int {
        isActive ? 1 : 0
    }
}

// MARK: - Filter aggregate

public struct WorkoutLibraryFilter: Hashable, Sendable, Codable {
    public var favorite: WorkoutLibraryFavoriteFilter
    public var date: WorkoutLibraryDateFilter
    public var source: WorkoutLibrarySourceFilter
    public var data: WorkoutLibraryDataFilters
    public var tags: WorkoutLibraryTagFilter
    public var route: WorkoutLibraryRouteFilter

    public init(
        favorite: WorkoutLibraryFavoriteFilter = .all,
        date: WorkoutLibraryDateFilter = .allTime,
        source: WorkoutLibrarySourceFilter = .all,
        data: WorkoutLibraryDataFilters = .none,
        tags: WorkoutLibraryTagFilter = .anyTags,
        route: WorkoutLibraryRouteFilter = .anyRoute
    ) {
        self.favorite = favorite
        self.date = date
        self.source = source
        self.data = data
        self.tags = tags
        self.route = route
    }

    public static let `default` = WorkoutLibraryFilter()

    public var isDefault: Bool {
        favorite == .all
            && date == .allTime
            && source == .all
            && !data.isActive
            && !tags.isActive
            && !route.isActive
    }

    public var activeFilterCount: Int {
        var count = 0
        if favorite != .all { count += 1 }
        if date != .allTime { count += 1 }
        if source != .all { count += 1 }
        count += data.activeCount
        count += tags.activeFilterCount
        count += route.activeFilterCount
        return count
    }
}

// MARK: - Query

public struct WorkoutLibraryQuery: Hashable, Sendable {
    public var searchText: String
    public var filter: WorkoutLibraryFilter
    public var sort: WorkoutLibrarySort
    /// Injected clock for relative date filters. Do not call `Date()` in entry loops.
    public var now: Date
    public var calendar: Calendar

    public init(
        searchText: String = "",
        filter: WorkoutLibraryFilter = .default,
        sort: WorkoutLibrarySort = .dateNewest,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.searchText = searchText
        self.filter = filter
        self.sort = sort
        self.now = now
        self.calendar = calendar
    }
}

// MARK: - Result

public struct WorkoutLibraryQueryResult: Sendable, Equatable {
    public let matchingIDs: [UUID]
    public let totalCount: Int
    public let filteredCount: Int
    public let query: WorkoutLibraryQuery

    public init(
        matchingIDs: [UUID],
        totalCount: Int,
        filteredCount: Int,
        query: WorkoutLibraryQuery
    ) {
        self.matchingIDs = matchingIDs
        self.totalCount = totalCount
        self.filteredCount = filteredCount
        self.query = query
    }
}
