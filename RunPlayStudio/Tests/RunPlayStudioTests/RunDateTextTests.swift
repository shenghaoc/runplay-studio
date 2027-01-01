import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct RunDateTextTests {
    private nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private nonisolated static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 7) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: 30)) ?? .distantPast
    }

    /// On 1 January 2027: yesterday, just under 12 months ago, exactly 12
    /// months ago, later on that day, and tomorrow.
    @Test(arguments: [
        ("en_US", date(2026, 12, 31), "Dec 31"), ("zh_Hans_CN", date(2026, 12, 31), "12月31日"),
        ("en_US", date(2026, 1, 2), "Jan 2"), ("zh_Hans_CN", date(2026, 1, 2), "1月2日"),
        ("en_US", date(2026, 1, 1), "1/1/2026"), ("zh_Hans_CN", date(2026, 1, 1), "2026/1/1"),
        ("en_US", date(2026, 1, 1, hour: 20), "1/1/2026"), ("zh_Hans_CN", date(2026, 1, 1, hour: 20), "2026/1/1"),
        ("en_US", date(2027, 1, 2), "1/2/2027"), ("zh_Hans_CN", date(2027, 1, 2), "2027/1/2"),
    ])
    func testShortDateHasNoYearForThePast12Months(locale: String, run: Date, expected: String) {
        let text = RunDateText.short(
            run, now: Self.date(2027, 1, 1), locale: Locale(identifier: locale), calendar: Self.calendar
        )
        #expect(text == expected)
    }

    @Test func testMenuTitleHasNameDateTimeAndDistance() {
        let start = Self.date(2026, 12, 31)
        let dated = WorkoutSummary(RunWorkout(
            metadata: WorkoutMetadata(name: "Morning Run", startDate: start),
            summary: RunSummary(totalDistanceMeters: 10_000)
        ))
        let title = "Morning Run · \(RunDateText.dateAndTime(start)) · \(dated.summary.formattedDistance)"
        #expect(RunDateText.menuTitle(for: dated) == title)
        #expect(RunDateText.menuTitle(for: dated, isOpen: true) == "\(title) (open run)")

        let undated = WorkoutSummary(RunWorkout(
            metadata: WorkoutMetadata(name: "Morning Run"), summary: RunSummary(totalDistanceMeters: 10_000)
        ))
        #expect(RunDateText.menuTitle(for: undated) == "Morning Run · \(undated.summary.formattedDistance)")
    }
}
