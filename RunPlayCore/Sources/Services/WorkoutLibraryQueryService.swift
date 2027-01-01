import Foundation

/// Protocol for injectable filtering/sorting of lightweight library entries.
public protocol WorkoutLibraryQuerying: Sendable {
    /// Filters and sorts `entries` by `query`. When the calling task is
    /// cancelled, throws `CancellationError`; callers treat that as
    /// cancellation, not as a failure.
    func execute(
        entries: [WorkoutLibraryEntry],
        documents: [UUID: WorkoutLibrarySearchDocument],
        query: WorkoutLibraryQuery
    ) async throws -> WorkoutLibraryQueryResult
}

/// Deterministic, cancellable library query service.
///
/// Filtering is linear in entry count; sorting is `O(n log n)`. Route-point
/// arrays are never accessed — only precomputed entry fields and search documents.
public struct WorkoutLibraryQueryService: WorkoutLibraryQuerying, Sendable {
    public init() {}

    public func execute(
        entries: [WorkoutLibraryEntry],
        documents: [UUID: WorkoutLibrarySearchDocument],
        query: WorkoutLibraryQuery
    ) async throws -> WorkoutLibraryQueryResult {
        try Task.checkCancellation()

        let searchTerms = WorkoutLibrarySearchTerms.parse(query.searchText)
        let dateBounds = Self.resolveDateBounds(
            filter: query.filter.date,
            now: query.now,
            calendar: query.calendar
        )

        var filtered: [WorkoutLibraryEntry] = []
        filtered.reserveCapacity(entries.count)

        for (index, entry) in entries.enumerated() {
            if index % 256 == 0 {
                try Task.checkCancellation()
            }

            guard Self.matchesFilters(
                entry: entry,
                filter: query.filter,
                dateBounds: dateBounds,
                calendar: query.calendar
            ) else {
                continue
            }

            if !searchTerms.isEmpty {
                let document = documents[entry.id]
                    ?? WorkoutLibrarySearchDocument.make(from: entry, calendar: query.calendar)
                guard searchTerms.matches(document) else { continue }
            }

            filtered.append(entry)
        }

        try Task.checkCancellation()

        let sorted = Self.sort(filtered, by: query.sort)
        try Task.checkCancellation()

        return WorkoutLibraryQueryResult(
            matchingIDs: sorted.map(\.id),
            totalCount: entries.count,
            filteredCount: sorted.count,
            query: query
        )
    }

    // MARK: - Date bounds

    public struct DateBounds: Hashable, Sendable {
        public let start: Date?
        public let end: Date?
        /// When true, `end` is exclusive (`date < end`); otherwise inclusive (`date <= end`).
        public let endExclusive: Bool
        /// When true, entries without a date are included (All Time / empty custom).
        public let includeMissingDates: Bool

        public init(
            start: Date?,
            end: Date?,
            endExclusive: Bool = false,
            includeMissingDates: Bool
        ) {
            self.start = start
            self.end = end
            self.endExclusive = endExclusive
            self.includeMissingDates = includeMissingDates
        }
    }

    public static func resolveDateBounds(
        filter: WorkoutLibraryDateFilter,
        now: Date,
        calendar: Calendar
    ) -> DateBounds {
        switch filter {
        case .allTime:
            return DateBounds(start: nil, end: nil, includeMissingDates: true)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -30, to: now) ?? now
            return DateBounds(start: start, end: now, endExclusive: false, includeMissingDates: false)
        case .last90Days:
            let start = calendar.date(byAdding: .day, value: -90, to: now) ?? now
            return DateBounds(start: start, end: now, endExclusive: false, includeMissingDates: false)
        case .currentCalendarYear:
            let year = calendar.dateInterval(of: .year, for: now)
            return DateBounds(start: year?.start, end: year?.end, endExclusive: true, includeMissingDates: false)
        case .custom(let start, let end):
            // Date pickers typically yield start-of-day values. Normalize so the
            // selected end calendar day is fully inclusive. The exclusive end is
            // the next day's start, which is not always the end day's start plus
            // one day: a day whose midnight daylight saving skips starts at
            // 01:00, and one day later is 01:00 on a day that starts at 00:00.
            let normalizedStart = calendar.startOfDay(for: start)
            let normalizedEndExclusive: Date? = end.flatMap { endDate in
                calendar.dateInterval(of: .day, for: endDate)?.end
            }
            return DateBounds(
                start: normalizedStart,
                end: normalizedEndExclusive,
                endExclusive: true,
                includeMissingDates: false
            )
        }
    }

    // MARK: - Filters

    public static func matchesFilters(
        entry: WorkoutLibraryEntry,
        filter: WorkoutLibraryFilter,
        dateBounds: DateBounds,
        calendar: Calendar
    ) -> Bool {
        _ = calendar
        guard matchesFavoriteSourceAndData(entry: entry, filter: filter) else {
            return false
        }

        guard matchesTagFilter(entry: entry, filter: filter.tags) else {
            return false
        }

        guard matchesRouteFilter(entry: entry, filter: filter.route) else {
            return false
        }

        if let limits = filter.limits, !matchesLimits(entry: entry, limits: limits) {
            return false
        }

        return matchesDateBounds(entry.startDate, dateBounds: dateBounds)
    }

    /// The favorite, source and required-data parts of the filter.
    private static func matchesFavoriteSourceAndData(
        entry: WorkoutLibraryEntry, filter: WorkoutLibraryFilter
    ) -> Bool {
        if filter.favorite == .favoritesOnly, !entry.isFavorite {
            return false
        }

        if let source = filter.source.matchingSource, entry.source != source {
            return false
        }

        if filter.data.requiresHeartRate, !entry.hasHeartRate {
            return false
        }
        if filter.data.requiresCorrectedElevation, !entry.hasCorrectedElevation {
            return false
        }
        if filter.data.requiresRecordedLaps, !entry.hasRecordedLaps {
            return false
        }
        return true
    }

    /// A run without a valid active pace matches no pace limit.
    private static func matchesLimits(entry: WorkoutLibraryEntry, limits: WorkoutLibraryLimits) -> Bool {
        if let limit = limits.distanceMeters, limit.isActive, !limit.contains(entry.totalDistanceMeters) {
            return false
        }
        if let limit = limits.elapsedSeconds, limit.isActive, !limit.contains(entry.totalElapsedSeconds) {
            return false
        }
        if let limit = limits.activePaceSecondsPerKilometer, limit.isActive {
            return validPace(entry).map(limit.contains) ?? false
        }
        return true
    }

    /// Whether a start date lies within the bounds; an entry without a date
    /// matches only when the bounds include missing dates.
    private static func matchesDateBounds(_ startDate: Date?, dateBounds: DateBounds) -> Bool {
        if dateBounds.start == nil, dateBounds.end == nil, dateBounds.includeMissingDates {
            return true
        }
        guard let date = startDate else {
            return dateBounds.includeMissingDates
        }
        if let start = dateBounds.start, date < start {
            return false
        }
        if let end = dateBounds.end {
            if dateBounds.endExclusive {
                if date >= end { return false }
            } else if date > end {
                return false
            }
        }
        return true
    }

    public static func matchesTagFilter(
        entry: WorkoutLibraryEntry,
        filter: WorkoutLibraryTagFilter
    ) -> Bool {
        switch filter {
        case .anyTags:
            return true
        case .untaggedOnly:
            return entry.tagIDs.isEmpty
        case .selected(let tagIDs, let match):
            if tagIDs.isEmpty {
                return true
            }
            switch match {
            case .any:
                return !entry.tagIDs.isDisjoint(with: tagIDs)
            case .all:
                return tagIDs.isSubset(of: entry.tagIDs)
            }
        }
    }

    public static func matchesRouteFilter(
        entry: WorkoutLibraryEntry,
        filter: WorkoutLibraryRouteFilter
    ) -> Bool {
        switch filter {
        case .anyRoute:
            return true
        case .ungroupedOnly:
            return entry.routeGroupID == nil
        case .group(let groupID):
            return entry.routeGroupID == groupID
        }
    }

    // MARK: - Sort

    public static func sort(
        _ entries: [WorkoutLibraryEntry],
        by sort: WorkoutLibrarySort
    ) -> [WorkoutLibraryEntry] {
        entries.sorted { lhs, rhs in
            compare(lhs, rhs, by: sort)
        }
    }

    /// Strict weak ordering comparator with deterministic UUID tie-breakers.
    public static func compare(
        _ lhs: WorkoutLibraryEntry,
        _ rhs: WorkoutLibraryEntry,
        by sort: WorkoutLibrarySort
    ) -> Bool {
        switch sort {
        case .libraryOrder:
            return tieBreak(lhs, rhs)

        case .dateNewest:
            return compare(lhs, rhs, ascending: false) { $0.startDate }
        case .dateOldest:
            return compare(lhs, rhs, ascending: true) { $0.startDate }

        case .nameAZ:
            return compareName(lhs, rhs, ascending: true)
        case .nameZA:
            return compareName(lhs, rhs, ascending: false)

        case .distanceLongest:
            return compare(lhs, rhs, ascending: false) { finite($0.totalDistanceMeters) }
        case .distanceShortest:
            return compare(lhs, rhs, ascending: true) { finite($0.totalDistanceMeters) }

        case .paceFastest:
            return compare(lhs, rhs, ascending: true, by: validPace)
        case .paceSlowest:
            return compare(lhs, rhs, ascending: false, by: validPace)

        case .elapsedLongest:
            return compare(lhs, rhs, ascending: false) { finite($0.totalElapsedSeconds) }
        case .elapsedShortest:
            return compare(lhs, rhs, ascending: true) { finite($0.totalElapsedSeconds) }
        }
    }

    /// Orders two entries by a key. An entry without a key sorts after every
    /// entry with one, in both directions. Equal keys, and two entries
    /// without a key, fall back to `tieBreak`.
    private static func compare<Key: Comparable>(
        _ lhs: WorkoutLibraryEntry,
        _ rhs: WorkoutLibraryEntry,
        ascending: Bool,
        by key: (WorkoutLibraryEntry) -> Key?
    ) -> Bool {
        switch (key(lhs), key(rhs)) {
        case let (l?, r?):
            if l != r {
                return ascending ? l < r : l > r
            }
            return tieBreak(lhs, rhs)
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return tieBreak(lhs, rhs)
        }
    }

    private static func compareName(
        _ lhs: WorkoutLibraryEntry,
        _ rhs: WorkoutLibraryEntry,
        ascending: Bool
    ) -> Bool {
        let left = lhs.displayName
        let right = rhs.displayName
        let order = left.localizedStandardCompare(right)
        if order != .orderedSame {
            if ascending {
                return order == .orderedAscending
            }
            return order == .orderedDescending
        }
        return tieBreak(lhs, rhs)
    }

    /// The sort key of a distance or a duration: nil when it is not finite.
    private static func finite(_ value: Double) -> Double? {
        value.isFinite ? value : nil
    }

    /// The sort key of the active pace: nil unless it is finite and above zero.
    private static func validPace(_ entry: WorkoutLibraryEntry) -> Double? {
        let pace = entry.activePaceSecondsPerKilometer
        return pace.isFinite && pace > 0 ? pace : nil
    }

    private static func tieBreak(_ lhs: WorkoutLibraryEntry, _ rhs: WorkoutLibraryEntry) -> Bool {
        if lhs.libraryIndex != rhs.libraryIndex {
            return lhs.libraryIndex < rhs.libraryIndex
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

// MARK: - Sidebar bounds

/// Centralized limits for compact sidebar sections.
public enum WorkoutLibrarySidebarPolicy: Sendable {
    public static let favoriteCap = 8
    public static let recentCap = 10
    /// Maximum smart collections shown before "All Smart Collections…".
    public static let smartCollectionCap = 8

    /// Favourites (library order), recent non-favourites (date desc), optional selected overflow.
    public static func sidebarSections(
        workouts: [WorkoutSummary],
        favoriteIDs: Set<UUID>,
        selectedWorkoutID: UUID?
    ) -> (
        favorites: [WorkoutSummary],
        recent: [WorkoutSummary],
        selectedOverflow: WorkoutSummary?
    ) {
        let ordered = sidebarOrder(workouts: workouts, favoriteIDs: favoriteIDs)
        let favorites = Array(ordered.favorites.prefix(favoriteCap))
        let favoriteShown = Set(favorites.map(\.id))
        let recent = Array(ordered.others.prefix(recentCap))
        let recentShown = Set(recent.map(\.id))

        var selectedOverflow: WorkoutSummary?
        if let selectedWorkoutID,
           let selected = workouts.first(where: { $0.id == selectedWorkoutID }),
           !favoriteShown.contains(selectedWorkoutID),
           !recentShown.contains(selectedWorkoutID) {
            selectedOverflow = selected
        }

        return (favorites, recent, selectedOverflow)
    }

    /// Every workout in the order of the sidebar, without its limits:
    /// favourites in library order, then the others with the newest first.
    public static func sidebarOrder(
        workouts: [WorkoutSummary],
        favoriteIDs: Set<UUID>
    ) -> (favorites: [WorkoutSummary], others: [WorkoutSummary]) {
        let others = workouts
            .filter { !favoriteIDs.contains($0.id) }
            .sorted { lhs, rhs in
                let ld = WorkoutLibraryEntry.canonicalStartDate(for: lhs)
                let rd = WorkoutLibraryEntry.canonicalStartDate(for: rhs)
                switch (ld, rd) {
                case let (l?, r?):
                    if l != r { return l > r }
                    return lhs.id.uuidString < rhs.id.uuidString
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            }
        return (workouts.filter { favoriteIDs.contains($0.id) }, others)
    }

    public static func hasMoreFavorites(favoriteCount: Int) -> Bool {
        favoriteCount > favoriteCap
    }
}
