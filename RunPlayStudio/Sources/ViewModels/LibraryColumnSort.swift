import Foundation
import RunPlayCore

/// The sort of All Runs as one of its column headers shows it. The library's
/// own sort mode stays the only state: the headers read it and set it.
nonisolated struct LibraryColumnSort: SortComparator {
    enum Column: CaseIterable {
        case date, name, distance, activePace, elapsed
    }

    let column: Column
    /// `.forward` puts the smallest value first: the oldest, shortest or fastest.
    var order: SortOrder

    /// The column, sorted as the first click on its header sorts it.
    init(_ column: Column) {
        self.column = column
        switch column {
        case .name, .activePace: order = .forward
        case .date, .distance, .elapsed: order = .reverse
        }
    }

    /// Nil for Library Order, which no column shows.
    init?(mode: WorkoutLibrarySort) {
        for column in Column.allCases {
            self.init(column)
            if self.mode == mode { return }
            order = order == .forward ? .reverse : .forward
            if self.mode == mode { return }
        }
        return nil
    }

    var mode: WorkoutLibrarySort {
        switch (column, order) {
        case (.date, .forward): .dateOldest
        case (.date, .reverse): .dateNewest
        case (.name, .forward): .nameAZ
        case (.name, .reverse): .nameZA
        case (.distance, .forward): .distanceShortest
        case (.distance, .reverse): .distanceLongest
        case (.activePace, .forward): .paceFastest
        case (.activePace, .reverse): .paceSlowest
        case (.elapsed, .forward): .elapsedShortest
        case (.elapsed, .reverse): .elapsedLongest
        }
    }

    func compare(_ lhs: WorkoutLibraryEntry, _ rhs: WorkoutLibraryEntry) -> Foundation.ComparisonResult {
        if WorkoutLibraryQueryService.compare(lhs, rhs, by: mode) { return .orderedAscending }
        return WorkoutLibraryQueryService.compare(rhs, lhs, by: mode) ? .orderedDescending : .orderedSame
    }
}

extension WorkoutLibraryViewModel {
    /// The sort as the table's headers show it: no column in Library Order.
    var columnSort: [LibraryColumnSort] {
        get { LibraryColumnSort(mode: sort).map { [$0] } ?? [] }
        set {
            if let first = newValue.first { sort = first.mode }
        }
    }
}
