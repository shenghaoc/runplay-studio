import FoundationModels

/// What a search sentence says. Numbers keep the unit that was said, and
/// nothing is calculated: ``PlainWordQuery`` turns this into filters.
nonisolated struct PlainWordReading: Equatable, Sendable {
    /// Words such as "last week", in the order in which they were said.
    var periods: [Period] = []
    var when: When?
    var distance: Distance?
    var duration: Duration?
    var pace: Pace?
    var order: Order?
    var favourite = false
    var heartRate = false
    var laps = false
    var fileFormat: FileFormat?
    var tags: [String] = []
    var otherWords: [String] = []

    nonisolated struct Period: Equatable, Sendable {
        var kind: Kind
        var relation = Relation.during
        nonisolated enum Kind: Sendable {
            case today, yesterday, thisWeek, lastWeek, thisMonth, lastMonth, thisYear, lastYear
            case dayBeforeYesterday, weekBeforeLast, monthBeforeLast, yearBeforeLast
        }
        nonisolated enum Relation: Sendable { case during, since, before }
    }

    @Generable
    nonisolated enum Comparison: String, Equatable, Sendable { case exactly, atLeast, atMost, between }

    @Generable
    nonisolated struct Distance: Equatable, Sendable {
        var comparison: Comparison
        var value: Double
        @Guide(description: "The second number of between. Otherwise 0.")
        var upperValue: Double
        var unit: Unit
        @Generable
        nonisolated enum Unit: String, Equatable, Sendable { case kilometres, miles, metres, halfMarathons, marathons }
    }

    @Generable
    nonisolated struct Clock: Equatable, Sendable {
        var hours: Int
        var minutes: Int
        var seconds: Int
    }

    @Generable
    nonisolated struct Duration: Equatable, Sendable {
        var comparison: Comparison
        var value: Clock
        @Guide(description: "The second time of between. Otherwise 0.")
        var upperValue: Clock
    }

    @Generable
    nonisolated struct Pace: Equatable, Sendable {
        var comparison: PaceComparison
        var minutes: Int
        var seconds: Int
        @Guide(description: "The second pace of between. Otherwise 0.")
        var upperMinutes: Int
        var upperSeconds: Int
        var per: Unit
        @Generable
        nonisolated enum PaceComparison: String, Equatable, Sendable { case exactly, fasterThan, slowerThan, between }
        @Generable
        nonisolated enum Unit: String, Equatable, Sendable { case kilometre, mile }
    }

    @Generable
    nonisolated struct When: Equatable, Sendable {
        var kind: Kind
        @Guide(description: "The number for lastDays, lastWeeks, lastMonths and lastYears. Otherwise 0.")
        var count: Int
        var date: NamedDate
        @Guide(description: "The second date of fromDateToDate. Otherwise all 0.")
        var endDate: NamedDate
        @Generable
        nonisolated enum Kind: String, Equatable, Sendable {
            case lastDays, lastWeeks, lastMonths, lastYears
            case onDate, sinceDate, beforeDate, fromDateToDate
        }
    }

    @Generable
    nonisolated struct NamedDate: Equatable, Sendable {
        @Guide(description: "Four digits, or 0 when no year is said.")
        var year: Int
        @Guide(description: "1 to 12, or 0 when no month is said.", .range(0...12))
        var month: Int
        @Guide(description: "1 to 31, or 0 when no day is said.", .range(0...31))
        var day: Int
    }

    nonisolated enum FileFormat: String, CaseIterable, Sendable { case gpx, tcx, fit, json }

    nonisolated enum Order: Sendable {
        case newest, oldest, longestDistance, shortestDistance, fastest, slowest, longestTime, shortestTime
    }
}
