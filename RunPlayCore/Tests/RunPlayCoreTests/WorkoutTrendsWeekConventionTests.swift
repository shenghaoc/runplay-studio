import Foundation
import Testing
@testable import RunPlayCore

/// Weekly Trends buckets follow the user's week-start convention, with
/// ISO 8601 as the default every existing caller keeps.
@Suite struct WorkoutTrendsWeekConventionTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// en_US and zh_TW: weeks start on Sunday, the first week holds 1 January.
    private let sundayFirst = WorkoutTrendsWeekConvention(firstWeekday: 1, minimumDaysInFirstWeek: 1)

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func row(_ date: Date) -> WorkoutTrendsSummaryRow {
        WorkoutTrendsSummaryRow(
            id: UUID(),
            startDate: date,
            recordedUTCOffsetSeconds: nil,
            distanceMeters: 5_000,
            activeSeconds: 1_500,
            averageHeartRateBPM: nil,
            ascentMeters: nil
        )
    }

    @Test func testDefaultConventionIsISO8601() {
        #expect(WorkoutTrendsWeekConvention.iso8601.firstWeekday == 2)
        #expect(WorkoutTrendsWeekConvention.iso8601.minimumDaysInFirstWeek == 4)
        // Sunday 13 September 2026 closes ISO week 37 whether or not the
        // convention is passed explicitly.
        let sunday = utcDate(2026, 9, 13)
        #expect(
            WorkoutTrendsAggregator.periodKey(for: sunday, period: .week, timeZone: utc) == WorkoutTrendsAggregator.periodKey(for: sunday, period: .week, timeZone: utc, weekConvention: .iso8601)
        )
    }

    @Test func testSundayStartWeekBeginsOnSunday() {
        let saturday = utcDate(2026, 9, 12)
        let sunday = utcDate(2026, 9, 13)
        let monday = utcDate(2026, 9, 14)

        // ISO: Saturday and Sunday share a week; Monday starts the next.
        let isoSaturday = WorkoutTrendsAggregator.periodKey(for: saturday, period: .week, timeZone: utc)
        let isoSunday = WorkoutTrendsAggregator.periodKey(for: sunday, period: .week, timeZone: utc)
        let isoMonday = WorkoutTrendsAggregator.periodKey(for: monday, period: .week, timeZone: utc)
        #expect(isoSaturday == isoSunday)
        #expect(isoSunday != isoMonday)

        // Sunday start: Sunday and Monday share a week; Saturday closes the last.
        let saturdayKey = WorkoutTrendsAggregator.periodKey(
            for: saturday, period: .week, timeZone: utc, weekConvention: sundayFirst
        )
        let sundayKey = WorkoutTrendsAggregator.periodKey(
            for: sunday, period: .week, timeZone: utc, weekConvention: sundayFirst
        )
        let mondayKey = WorkoutTrendsAggregator.periodKey(
            for: monday, period: .week, timeZone: utc, weekConvention: sundayFirst
        )
        #expect(saturdayKey != sundayKey)
        #expect(sundayKey == mondayKey)

        let bounds = WorkoutTrendsAggregator.periodBounds(
            for: sundayKey, timeZone: utc, weekConvention: sundayFirst
        )
        #expect(bounds.start == utcDate(2026, 9, 13, 0))
        #expect(bounds.end == utcDate(2026, 9, 20, 0))
    }

    @Test func testAggregationBucketsByTheGivenConvention() {
        let rows = [row(utcDate(2026, 9, 12)), row(utcDate(2026, 9, 13)), row(utcDate(2026, 9, 14))]
        let now = utcDate(2026, 9, 15)

        let iso = WorkoutTrendsAggregator.aggregate(
            rows: rows, period: .week, range: .allTime, now: now,
            displayTimeZone: utc, fallbackBucketingTimeZone: utc
        )
        #expect(iso.buckets.map(\.runCount) == [2, 1])

        let sundayStart = WorkoutTrendsAggregator.aggregate(
            rows: rows, period: .week, range: .allTime, now: now,
            displayTimeZone: utc, fallbackBucketingTimeZone: utc,
            weekConvention: sundayFirst
        )
        #expect(sundayStart.buckets.map(\.runCount) == [1, 2])
        #expect(sundayStart.includedRunCount == 3)
    }

    @Test func testSundayStartEnumeratesAcrossTheYearBoundary() {
        // Week enumeration walks keys in the convention's own numbering.
        let rows = [row(utcDate(2026, 12, 20)), row(utcDate(2027, 1, 5))]
        let aggregation = WorkoutTrendsAggregator.aggregate(
            rows: rows, period: .week, range: .allTime, now: utcDate(2027, 1, 6),
            displayTimeZone: utc, fallbackBucketingTimeZone: utc,
            weekConvention: sundayFirst
        )
        #expect(aggregation.buckets.count == 3)
        #expect(aggregation.buckets.map(\.runCount) == [1, 0, 1])
        let starts = aggregation.buckets.map {
            WorkoutTrendsAggregator.periodBounds(for: $0.id, timeZone: utc, weekConvention: sundayFirst).start
        }
        #expect(starts == [utcDate(2026, 12, 20, 0), utcDate(2026, 12, 27, 0), utcDate(2027, 1, 3, 0)])
    }

    @Test func testConventionFromCalendarReadsItsFirstWeekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 1
        calendar.minimumDaysInFirstWeek = 1
        #expect(WorkoutTrendsWeekConvention(calendar: calendar) == sundayFirst)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        #expect(WorkoutTrendsWeekConvention(calendar: calendar) == .iso8601)
    }

    @Test func testConventionClampsOutOfRangeValues() {
        let clamped = WorkoutTrendsWeekConvention(firstWeekday: 9, minimumDaysInFirstWeek: 0)
        #expect(clamped.firstWeekday == 7)
        #expect(clamped.minimumDaysInFirstWeek == 1)
    }
}
