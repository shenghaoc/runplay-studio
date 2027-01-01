import Foundation
import RunPlayCore

/// The search and filters that a ``PlainWordReading`` asks for. All unit
/// conversion and date arithmetic is here.
nonisolated struct PlainWordQuery: Equatable, Sendable {
    var searchText: String
    var filter: WorkoutLibraryFilter
    /// Nil when the sentence asks for no order.
    var sort: WorkoutLibrarySort?

    /// Nil when the reading has no usable filter or order. A part with an
    /// impossible value, such as a minimum above the maximum, is left out.
    init?(_ reading: PlainWordReading, tags: [WorkoutTag], now: Date, calendar: Calendar) {
        // The reading holds the names of existing tags.
        let tagIDs = Set(tags.filter { reading.tags.contains($0.name) }.map(\.id))
        let limits = WorkoutLibraryLimits(
            distanceMeters: reading.distance.flatMap(Self.limit),
            elapsedSeconds: reading.duration.flatMap(Self.limit),
            activePaceSecondsPerKilometer: reading.pace.flatMap(Self.limit)
        )
        filter = WorkoutLibraryFilter(
            favorite: reading.favourite ? .favoritesOnly : .all,
            date: PlainWordDates(now: now, calendar: calendar).filter(for: reading) ?? .allTime,
            source: reading.fileFormat.flatMap { WorkoutLibrarySourceFilter(rawValue: $0.rawValue) } ?? .all,
            data: WorkoutLibraryDataFilters(
                requiresHeartRate: reading.heartRate,
                requiresRecordedLaps: reading.laps
            ),
            tags: tagIDs.isEmpty ? .anyTags : .selected(tagIDs: tagIDs, match: tagIDs.count > 1 ? .all : .any),
            limits: limits.isActive ? limits : nil
        )
        sort = reading.order.flatMap { Self.sorts[$0] }
        searchText = reading.otherWords.joined(separator: " ")
        if filter.isDefault, sort == nil { return nil }
    }

    private static let sorts: [PlainWordReading.Order: WorkoutLibrarySort] = [
        .newest: .dateNewest, .oldest: .dateOldest,
        .longestDistance: .distanceLongest, .shortestDistance: .distanceShortest,
        .fastest: .paceFastest, .slowest: .paceSlowest,
        .longestTime: .elapsedLongest, .shortestTime: .elapsedShortest,
    ]

    // MARK: - Limits

    /// "10 km" means within 5 %.
    private static func about(_ value: Double) -> WorkoutLibraryLimit {
        WorkoutLibraryLimit(minimum: value * 0.95, maximum: value * 1.05)
    }

    private static func limit(
        _ comparison: PlainWordReading.Comparison, _ value: Double, _ upperValue: Double
    ) -> WorkoutLibraryLimit? {
        guard value.isFinite, value > 0 else { return nil }
        switch comparison {
        case .exactly: return about(value)
        case .atLeast: return WorkoutLibraryLimit(minimum: value)
        case .atMost: return WorkoutLibraryLimit(maximum: value)
        case .between:
            guard upperValue.isFinite, value <= upperValue else { return nil }
            return WorkoutLibraryLimit(minimum: value, maximum: upperValue)
        }
    }

    private static let metersPerMile = 1_609.344

    private static func limit(_ distance: PlainWordReading.Distance) -> WorkoutLibraryLimit? {
        let meters: Double = switch distance.unit {
        case .metres: 1
        case .kilometres: 1_000
        case .miles: metersPerMile
        case .halfMarathons: 21_097.5
        case .marathons: 42_195
        }
        return limit(distance.comparison, distance.value * meters, distance.upperValue * meters)
    }

    private static func limit(_ duration: PlainWordReading.Duration) -> WorkoutLibraryLimit? {
        guard let value = seconds(duration.value), let upperValue = seconds(duration.upperValue) else { return nil }
        return limit(duration.comparison, value, upperValue)
    }

    private static func limit(_ pace: PlainWordReading.Pace) -> WorkoutLibraryLimit? {
        let value = PlainWordReading.Clock(hours: 0, minutes: pace.minutes, seconds: pace.seconds)
        let upperValue = PlainWordReading.Clock(hours: 0, minutes: pace.upperMinutes, seconds: pace.upperSeconds)
        guard let value = seconds(value), let upperValue = seconds(upperValue) else { return nil }
        let kilometres = pace.per == .mile ? metersPerMile / 1_000 : 1
        // A faster pace has fewer seconds.
        let comparison: PlainWordReading.Comparison = switch pace.comparison {
        case .exactly: .exactly
        case .fasterThan: .atMost
        case .slowerThan: .atLeast
        case .between: .between
        }
        return limit(comparison, value / kilometres, upperValue / kilometres)
    }

    /// Nil when a part is negative.
    private static func seconds(_ clock: PlainWordReading.Clock) -> Double? {
        guard min(clock.hours, clock.minutes, clock.seconds) >= 0 else { return nil }
        return Double(clock.hours) * 3_600 + Double(clock.minutes) * 60 + Double(clock.seconds)
    }
}

// MARK: - Dates

/// Turns a said date or period into the date filter. Weeks follow the
/// injected calendar. Named months and years are Gregorian.
private nonisolated struct PlainWordDates {
    let now: Date
    let calendar: Calendar
    private let gregorian: Calendar

    init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.gregorian = gregorian
    }

    /// The unit of a calendar period and how many units ago it was.
    private static let periods: [PlainWordReading.Period.Kind: (unit: Calendar.Component, ago: Int)] = [
        .today: (.day, 0), .yesterday: (.day, 1),
        .thisWeek: (.weekOfYear, 0), .lastWeek: (.weekOfYear, 1),
        .thisMonth: (.month, 0), .lastMonth: (.month, 1),
        .thisYear: (.year, 0), .lastYear: (.year, 1),
        .dayBeforeYesterday: (.day, 2), .weekBeforeLast: (.weekOfYear, 2),
        .monthBeforeLast: (.month, 2), .yearBeforeLast: (.year, 2),
    ]

    func filter(for reading: PlainWordReading) -> WorkoutLibraryDateFilter? {
        reading.when.flatMap { filter(for: withYears(of: reading.periods, $0)) }
            ?? reading.periods.first.flatMap(filter)
    }

    /// In "February to August this year", the period gives the dates their
    /// year, also when they have not started yet.
    private func withYears(
        of periods: [PlainWordReading.Period], _ when: PlainWordReading.When
    ) -> PlainWordReading.When {
        let currentYear = gregorian.component(.year, from: now)
        let years = periods.compactMap { period -> Int? in
            switch period.kind {
            case .thisYear: currentYear
            case .lastYear: currentYear - 1
            case .yearBeforeLast: currentYear - 2
            default: nil
            }
        }
        guard let first = years.first, when.date.year == 0, when.date.month > 0 else { return when }
        var result = when
        result.date.year = first
        if years.count > 1, when.endDate.year == 0, when.endDate.month > 0 { result.endDate.year = years[1] }
        return result
    }

    private func filter(for period: PlainWordReading.Period) -> WorkoutLibraryDateFilter? {
        guard let (unit, ago) = Self.periods[period.kind],
              let date = calendar.date(byAdding: unit, value: -ago, to: now),
              let interval = calendar.dateInterval(of: unit, for: date) else { return nil }
        switch period.relation {
        case .during: return period.kind == .thisYear ? .currentCalendarYear : custom(interval)
        case .since: return .custom(start: interval.start, end: nil)
        case .before: return before(interval.start)
        }
    }

    private func filter(for when: PlainWordReading.When) -> WorkoutLibraryDateFilter? {
        switch when.kind {
        case .lastDays: rolling(.day, count: when.count)
        case .lastWeeks: rolling(.weekOfYear, count: when.count)
        case .lastMonths: rolling(.month, count: when.count)
        case .lastYears: rolling(.year, count: when.count)
        case .onDate: interval(when.date).map(custom)
        case .sinceDate: interval(when.date).map { .custom(start: $0.start, end: nil) }
        case .beforeDate: interval(when.date).map { before($0.start) }
        case .fromDateToDate: range(from: when.date, to: when.endDate).map(custom)
        }
    }

    /// The filter needs a start. No imported run is this old.
    private func before(_ end: Date) -> WorkoutLibraryDateFilter {
        custom(DateInterval(start: min(Date(timeIntervalSince1970: 0), end), end: end))
    }

    /// The end is the last second, because the filter includes the end day.
    private func custom(_ interval: DateInterval) -> WorkoutLibraryDateFilter {
        .custom(start: interval.start, end: interval.end.addingTimeInterval(-1))
    }

    private func rolling(_ unit: Calendar.Component, count: Int) -> WorkoutLibraryDateFilter? {
        guard (1...10_000).contains(count) else { return nil }
        if unit == .day, count == 30 { return .last30Days }
        if unit == .day, count == 90 { return .last90Days }
        return calendar.date(byAdding: unit, value: -count, to: now).map { .custom(start: $0, end: now) }
    }

    /// The day, month or year that `date` names. Without a year it is the
    /// latest one that has started.
    private func interval(_ date: PlainWordReading.NamedDate) -> DateInterval? {
        if date.year != 0 { return interval(date, year: date.year) }
        guard date.month > 0 else { return nil }
        let currentYear = gregorian.component(.year, from: now)
        // Eight years hold a 29 February.
        return (0...8).lazy
            .compactMap { interval(date, year: currentYear - $0) }
            .first { $0.start <= now }
    }

    private func interval(_ date: PlainWordReading.NamedDate, year: Int) -> DateInterval? {
        guard (1_970...9_999).contains(year), date.day == 0 || date.month > 0 else { return nil }
        let components = DateComponents(year: year, month: max(date.month, 1), day: max(date.day, 1))
        guard components.isValidDate(in: gregorian), let start = gregorian.date(from: components) else { return nil }
        let unit: Calendar.Component = date.month == 0 ? .year : date.day == 0 ? .month : .day
        return gregorian.dateInterval(of: unit, for: start)
    }

    /// A date without a year takes it from the other date.
    private func range(from first: PlainWordReading.NamedDate, to last: PlainWordReading.NamedDate) -> DateInterval? {
        guard first.year != 0 || first.month > 0, last.year != 0 || last.month > 0 else { return nil }
        if first.year != 0 {
            guard let start = interval(first),
                  // "November last year to February" ends in the next year.
                  let end = (last.year != 0 ? [last.year] : [first.year, first.year + 1])
                      .compactMap({ interval(last, year: $0) }).first(where: { start.start <= $0.start }) else { return nil }
            return DateInterval(start: start.start, end: end.end)
        }
        guard let end = interval(last) else { return nil }
        let year = gregorian.component(.year, from: end.start)
        let start = [year, last.month > 0 ? year - 1 : year]
            .compactMap { interval(first, year: $0) }
            .first { $0.start <= end.start }
        return start.map { DateInterval(start: $0.start, end: end.end) }
    }
}
