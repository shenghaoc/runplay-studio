import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The route filter menus' secondary line (issue #134): run count and date
/// span per route, derived from library entries.
@Suite struct RouteGroupMenuDetailTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let english = Locale(identifier: "en_US")

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func entry(group: UUID?, start: Date?) -> WorkoutLibraryEntry {
        var workout = RunWorkout(routePoints: [])
        workout.metadata.startDate = start
        return WorkoutLibraryEntry.make(
            from: WorkoutSummary(workout),
            manifestIndex: 0,
            isFavorite: false,
            routeGroupID: group
        )
    }

    private func subtitle(_ detail: RouteGroupMenuDetail) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return detail.subtitle(locale: english, calendar: calendar, timeZone: utc)
    }

    @Test func testDetailsCountMembersAndSpanTheirDates() throws {
        let route = UUID()
        let other = UUID()
        let details = RouteGroupMenuDetail.details(for: [
            entry(group: route, start: date(2026, 8, 20)),
            entry(group: route, start: date(2026, 3, 2)),
            entry(group: route, start: nil),
            entry(group: other, start: date(2026, 5, 1)),
            entry(group: nil, start: date(2026, 1, 1))
        ])

        #expect(details.count == 2, "ungrouped runs contribute to no route")
        let detail = try #require(details[route])
        #expect(detail.runCount == 3, "an undated member still counts as a run")
        #expect(detail.firstRunDate == date(2026, 3, 2))
        #expect(detail.lastRunDate == date(2026, 8, 20))
        #expect(details[other]?.runCount == 1)
    }

    @Test func testSubtitleShowsCountAndMonthSpan() {
        let text = subtitle(RouteGroupMenuDetail(
            runCount: 5,
            firstRunDate: date(2026, 3, 2),
            lastRunDate: date(2026, 8, 20)
        ))
        #expect(text.hasPrefix("5 runs · "), "got \(text)")
        #expect(text.contains("Mar"), "got \(text)")
        #expect(text.hasSuffix("Aug 2026"), "got \(text)")
    }

    @Test func testSubtitleCollapsesASingleMonthAndSingularisesOneRun() {
        #expect(
            subtitle(RouteGroupMenuDetail(runCount: 1, firstRunDate: date(2026, 3, 2), lastRunDate: date(2026, 3, 2))) == "1 run · Mar 2026"
        )
        #expect(
            subtitle(RouteGroupMenuDetail(runCount: 2, firstRunDate: date(2026, 3, 2), lastRunDate: date(2026, 3, 30))) == "2 runs · Mar 2026"
        )
    }

    @Test func testSubtitleWithoutDatesIsTheCountAlone() {
        #expect(subtitle(RouteGroupMenuDetail(runCount: 4)) == "4 runs")
    }

    /// Two routes whose names collide on the bare base name still read
    /// differently on the secondary line.
    @Test func testSpanningYearsNamesBothYears() {
        let text = subtitle(RouteGroupMenuDetail(
            runCount: 12,
            firstRunDate: date(2025, 11, 5),
            lastRunDate: date(2026, 2, 1)
        ))
        #expect(text.contains("2025") && text.contains("2026"), "got \(text)")
    }
}
