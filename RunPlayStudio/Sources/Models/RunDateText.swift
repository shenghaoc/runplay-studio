import Foundation
import RunPlayCore

/// The date texts that tell runs with the same name apart. They use the Mac's
/// time zone, as All Runs and the run's details do.
enum RunDateText {
    /// The start date and time, as the Date column of All Runs shows them.
    static func dateAndTime(
        _ date: Date, locale: Locale = .autoupdatingCurrent, calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        date.formatted(Date.FormatStyle(
            date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ))
    }

    /// The day and month of a run from the past 12 months. Any other run has a
    /// numeric date with its year: it is shorter than one with the month's name.
    static func short(
        _ date: Date, now: Date = .now, locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day()
        // By day: a run on today's date of last year needs its year at any hour.
        let isPastYear = date <= now && calendar.date(byAdding: .month, value: -12, to: now).map {
            calendar.compare(date, to: $0, toGranularity: .day) == .orderedDescending
        } == true
        return date.formatted(isPastYear ? style.month(.abbreviated) : style.month(.defaultDigits).year())
    }

    /// A run's entry in the "Compare With" menu: name, date, start time and
    /// distance. A run without a date has none in its entry.
    static func menuTitle(for run: WorkoutSummary, isOpen: Bool = false) -> String {
        let date = WorkoutLibraryEntry.canonicalStartDate(for: run).map { dateAndTime($0) }
        let title = [run.displayName, date, run.summary.formattedDistance].compactMap(\.self).joined(separator: " · ")
        return isOpen ? studioLocalized("\(title) (open run)") : title
    }
}
