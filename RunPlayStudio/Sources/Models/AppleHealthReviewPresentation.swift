import Foundation
import RunPlayCore

/// Everything the Apple Health review sheet shows about one candidate.
///
/// The sheet lays out these values; it does not derive them. Wording and the
/// selection rules live here so they can be tested without a window, and so the
/// view cannot become a second place where a distance is formatted or a flag is
/// interpreted.
///
/// Nothing here re-derives what `RunPlayCore` decided: route presence is
/// `hasRoute`, distance provenance is `distanceProvenance`, and a duplicate's
/// wording is its `statusDetail`.
enum AppleHealthReviewPresentation {

    // MARK: - Identity

    /// A readable name for a `HKWorkoutActivityType…` value.
    ///
    /// The export stores the HealthKit constant verbatim, which is not something
    /// to put in front of a reader. An unrecognized shape is returned unchanged
    /// rather than guessed at.
    static func activityName(_ rawActivityType: String) -> String {
        let prefix = "HKWorkoutActivityType"
        var remainder = rawActivityType
        if remainder.hasPrefix(prefix) { remainder.removeFirst(prefix.count) }
        guard !remainder.isEmpty else { return studioLocalized("Workout") }
        // Only running workouts are offered for import, so running is the one type
        // with a translation; any other type is the export's own constant, spaced.
        if remainder == "Running" { return studioLocalized("Running") }
        return spaced(remainder)
    }

    /// Split UpperCamelCase into words, keeping acronym runs together.
    private static func spaced(_ identifier: String) -> String {
        var words: [String] = []
        var current = ""
        let characters = Array(identifier)
        for (index, character) in characters.enumerated() {
            if character.isUppercase, !current.isEmpty {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                // A word starts at a lowercase→uppercase boundary ("PoolSwim") or
                // at the last capital of an acronym run ("HRTraining").
                if previous.isLowercase || previous.isNumber || (next?.isLowercase ?? false) {
                    words.append(current)
                    current = ""
                }
            }
            current.append(character)
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: " ")
    }

    // MARK: - Duration and distance

    /// The workout's span, from its window.
    ///
    /// The window is the only duration a candidate has: a route-less one has no
    /// timestamps to measure, and deriving one from a statistic would state a
    /// number the export never gave for this row.
    static func durationText(_ window: AppleHealthWorkoutWindow, locale: Locale = .autoupdatingCurrent) -> String {
        let seconds = max(0, window.endSeconds - window.startSeconds)
        // Hours and minutes from an hour up, minutes and seconds below it, each
        // unit in the locale's narrow form ("20m 0s", "20分钟0秒").
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 3_600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(seconds).formatted(
            .units(allowed: units, width: .narrow, zeroValueUnits: .show(length: 1)).locale(locale)
        )
    }

    /// The distance the export reports for this candidate, or a dash.
    ///
    /// A dash is not a zero: a routed candidate often carries no distance
    /// statistic because its route is where the distance comes from, and a
    /// route-less one with none has no distance to state. `distanceHelp` says
    /// which of those the dash means.
    static func distanceText(_ candidate: AppleHealthWorkoutCandidate, locale: Locale? = nil) -> String {
        guard let meters = reportedMeters(candidate) else { return "—" }
        return DisplayFormatter.formatDistanceKm(meters, locale: locale)
    }

    /// Where the distance column's number comes from.
    ///
    /// Stated rather than implied: a review that showed a figure without saying
    /// whether the export reported it or the route will measure it would invite
    /// comparing two columns that are not the same quantity. A routed workout's
    /// figure, when it has one, is still the export's: the route is not read
    /// until the import, and what it measures can differ.
    static func distanceHelp(_ candidate: AppleHealthWorkoutCandidate) -> String {
        guard candidate.distanceProvenance == .gpsDerived else {
            // A route-less workout's only distance is the export's; a dash
            // means the export gave none, not that it reported one.
            return reportedMeters(candidate) == nil
                ? studioLocalized("The export reports no distance for this workout")
                : studioLocalized("Reported by the export itself")
        }
        return reportedMeters(candidate) == nil
            ? studioLocalized("Measured from this workout's route when it is imported")
            : studioLocalized("Reported by the export. The imported run's distance is measured from its route.")
    }

    /// The export's distance for a candidate, when it gives a usable one.
    private static func reportedMeters(_ candidate: AppleHealthWorkoutCandidate) -> Double? {
        guard let meters = candidate.sourceDistanceMeters, meters.isFinite, meters > 0 else {
            return nil
        }
        return meters
    }

    // MARK: - Route and heart rate

    static func hasRoute(_ candidate: AppleHealthWorkoutCandidate) -> Bool {
        candidate.hasRoute
    }

    /// What the Route column shows for a candidate.
    ///
    /// A named file the export lacks is its own state, not "no route": the row
    /// tells the reader this run will import without the map its workout names.
    enum RouteIndicator: Equatable {
        case present
        case absent
        case missingFile
    }

    static func routeIndicator(_ candidate: AppleHealthWorkoutCandidate) -> RouteIndicator {
        if candidate.namesMissingRouteFile { return .missingFile }
        return candidate.hasRoute ? .present : .absent
    }

    static func hasHeartRate(_ candidate: AppleHealthWorkoutCandidate) -> Bool {
        !candidate.heartRate.isEmpty
    }

    static func routeAccessibilityLabel(_ candidate: AppleHealthWorkoutCandidate) -> String {
        switch routeIndicator(candidate) {
        case .present: return studioLocalized("Has a route")
        case .absent: return studioLocalized("No route")
        case .missingFile: return studioLocalized("Names a route file the export doesn't contain")
        }
    }

    static func heartRateAccessibilityLabel(_ candidate: AppleHealthWorkoutCandidate) -> String {
        candidate.heartRate.isEmpty ? studioLocalized("No heart rate") : studioLocalized("Has heart rate")
    }

    // MARK: - Flags and selection

    /// Why a flagged candidate will not be imported unless the user says so.
    ///
    /// Composed from what Core decided rather than reworded: the summary says
    /// what the flag is and the detail says what it matched.
    static func flagText(_ candidate: AppleHealthWorkoutCandidate) -> String? {
        guard candidate.status != .ready else { return nil }
        guard let detail = candidate.statusDetail else {
            return candidate.status.userFacingSummary
        }
        return studioLocalized("\(candidate.status.userFacingSummary) — \(detail)")
    }

    /// Includes the full reason represented visually by the warning icon.
    static func rowAccessibilityLabel(_ candidate: AppleHealthWorkoutCandidate) -> String {
        [
            studioLocalized("Import \(activityName(candidate.window.activityType))"),
            dateText(candidate.window),
            studioLocalized("Duration \(durationText(candidate.window))"),
            studioLocalized("Distance \(distanceText(candidate)), \(distanceHelp(candidate))"),
            routeAccessibilityLabel(candidate),
            heartRateAccessibilityLabel(candidate),
            flagText(candidate) ?? studioLocalized("Ready, no duplicates found"),
        ].joined(separator: "; ")
    }

    /// Focus is independent of which rows are checked for import.
    static func flagDetailText(
        selectedCandidate: AppleHealthWorkoutCandidate?, flaggedCount: Int
    ) -> String? {
        if let selectedCandidate, let reason = flagText(selectedCandidate) { return reason }
        guard flaggedCount > 0 else { return nil }
        return studioLocalized("\(flaggedCount) rows flagged as duplicates or possible duplicates.")
    }

    /// The candidates that start checked: only the unflagged ones.
    static func defaultSelection(_ candidates: [AppleHealthWorkoutCandidate]) -> Set<String> {
        Set(candidates.filter(\.isSelectedByDefault).map(\.id))
    }

    static func readyCount(_ candidates: [AppleHealthWorkoutCandidate]) -> Int {
        candidates.count { $0.status == .ready }
    }

    static func flaggedCount(_ candidates: [AppleHealthWorkoutCandidate]) -> Int {
        candidates.count { $0.status != .ready }
    }

    /// The import checkboxes after Space on the rows selected in the table.
    ///
    /// One rule for one row or several: if any of the rows is unchecked, all of
    /// them become checked; only when every one is already checked do they all
    /// become unchecked. A flagged row toggles like any other, because its flag
    /// decides only that it starts unchecked.
    static func toggledImportSelection(
        _ checked: Set<String>,
        togglingRows rows: Set<String>
    ) -> Set<String> {
        guard !rows.isEmpty else { return checked }
        return rows.isSubset(of: checked) ? checked.subtracting(rows) : checked.union(rows)
    }

    /// The footer Import button's title for a number of checked rows.
    static func importButtonTitle(selectedCount: Int) -> String {
        studioLocalized("Import \(selectedCount) Workouts")
    }

    /// Whether the Import button can be pressed: at least one row is checked.
    static func canImport(selectedCount: Int) -> Bool {
        selectedCount > 0
    }

    /// Whether the progress view's Cancel can be pressed. Saving the library
    /// cannot be interrupted.
    static func canCancel(during phase: AppleHealthImportProgress.Phase) -> Bool {
        phase != .committing
    }

    // MARK: - Filtering

    /// The candidates a review should show, in export order.
    ///
    /// Search matches the fields the table shows, so a reader can find a row by
    /// whatever is in front of them. Flagged rows are hidden only by the
    /// explicit switch, never by the search box: a hidden duplicate is the one a
    /// user would most regret not seeing.
    static func filtered(
        _ candidates: [AppleHealthWorkoutCandidate],
        query: String,
        flaggedOnly: Bool
    ) -> [AppleHealthWorkoutCandidate] {
        var list = flaggedOnly ? candidates.filter { $0.status != .ready } : candidates
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            list = list.filter { candidate in
                [
                    activityName(candidate.window.activityType),
                    candidate.window.activityType,
                    candidate.status.userFacingSummary,
                    flagText(candidate) ?? "",
                    candidate.routeArchivePath ?? "",
                    dateText(candidate.window),
                ].joined(separator: "\n").lowercased().contains(needle)
            }
        }
        return list.sorted { $0.sourceIndex < $1.sourceIndex }
    }

    /// The date a row shows, as text, so search can match what is displayed.
    ///
    /// In the offset the workout was recorded at, so the clock time is the one
    /// the runner saw wherever this Mac is, with that offset beside it.
    static func dateText(_ window: AppleHealthWorkoutWindow) -> String {
        dateText(
            startSeconds: window.startSeconds,
            utcOffsetSeconds: window.utcOffsetSeconds
        )
    }

    /// Without a recorded offset the time is shown in this Mac's time zone,
    /// unmarked.
    static func dateText(startSeconds: Int64, utcOffsetSeconds: Int? = nil) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(startSeconds))
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        guard let utcOffsetSeconds, let recorded = TimeZone(secondsFromGMT: utcOffsetSeconds) else {
            return date.formatted(style)
        }
        style.timeZone = recorded
        return date.formatted(style) + offsetText(utcOffsetSeconds)
    }

    /// The recorded UTC offset, when the export stated one.
    ///
    /// Shown because it is what the workout's local time means, and because
    /// `WorkoutMetadata.recordedUTCOffsetSeconds` carries it into the library:
    /// two runs that look an hour apart on the clock can be the same instant.
    static func offsetText(_ utcOffsetSeconds: Int) -> String {
        guard utcOffsetSeconds != 0 else { return " (UTC)" }
        let magnitude = abs(utcOffsetSeconds)
        return String(
            format: " (UTC%@%02d:%02d)",
            utcOffsetSeconds < 0 ? "−" : "+",
            magnitude / 3_600,
            (magnitude % 3_600) / 60
        )
    }

    /// Shared by review and final report, including exports with no runs.
    static func skippedNonRunningText(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return studioLocalized(
            "\(count) non-running workouts were skipped. Only running workouts are offered for import."
        )
    }

    // MARK: - Report rows

    /// One row of the post-import detail list.
    static func itemTitle(_ item: AppleHealthImportItemResult) -> String {
        "\(activityName(item.activityType)) · \(dateText(startSeconds: item.startSeconds, utcOffsetSeconds: item.utcOffsetSeconds))"
    }

    /// What happened to one candidate, as the report's second column.
    ///
    /// `discarded` is deliberately not "failed": the workout was built and
    /// staged and the library simply never received it. Calling it failed would
    /// blame the file; calling it imported would claim something untrue.
    static func itemOutcomeText(_ item: AppleHealthImportItemResult) -> String {
        switch item.outcome {
        case .imported: return studioLocalized("Imported")
        case .importedWithoutRoute: return studioLocalized("Imported without its route")
        case .alreadyInLibrary: return studioLocalized("Already in your library")
        case .discarded: return studioLocalized("Ready but not saved")
        case .failed: return studioLocalized("Could not be read")
        }
    }
}

/// The post-import report, in words a person would use.
///
/// Built entirely from an `AppleHealthImportReport`, because the two counts that
/// make an import come up short — a workout the export described that could not
/// be read, and a route a workout named that the archive does not hold — are
/// invisible in a list of imported runs. A report that showed only what was
/// imported would look complete while the export was not.
struct AppleHealthImportSummary: Equatable {

    enum Outcome: Equatable {
        /// Runs reached the library.
        case added
        /// Nothing was new, and nothing went wrong.
        case nothingNew
        case cancelled
        case failed
    }

    let outcome: Outcome
    let headline: String
    /// Plain-language sentences, most important first. Empty when there is
    /// nothing beyond the headline worth saying.
    let lines: [String]
    /// The two archive-level counts, so a report can show them as figures as
    /// well as in prose.
    let droppedWorkoutCount: Int
    let unmatchedRouteReferenceCount: Int

    init(report: AppleHealthImportReport) {
        self.droppedWorkoutCount = report.droppedWorkoutCount
        self.unmatchedRouteReferenceCount = report.unmatchedRouteReferenceCount

        let added = report.addedWorkoutCount
        if report.commitFailed {
            self.outcome = .failed
            self.headline = studioLocalized("The import could not be saved")
        } else if report.wasCancelled {
            self.outcome = .cancelled
            self.headline = studioLocalized("Import cancelled")
        } else if added > 0 {
            self.outcome = .added
            self.headline = studioLocalized("Imported \(added) runs")
        } else if report.failedCount > 0 {
            // Nothing was added and something could not be read. That is not
            // "nothing new", which promises nothing went wrong.
            self.outcome = .failed
            self.headline = studioLocalized("No runs could be imported")
        } else {
            self.outcome = .nothingNew
            self.headline = studioLocalized("Nothing new to add")
        }

        var lines: [String] = []
        // A cancelled pass committed nothing, however far it had got. Say so
        // first, so the outcome is never ambiguous.
        if outcome == .cancelled {
            lines.append(BatchImportReportPresentation.cancelledNotice)
        }
        if let skipped = AppleHealthReviewPresentation.skippedNonRunningText(report.excludedWorkoutCount) {
            lines.append(skipped)
        }
        // One sentence per nonzero count, each a whole catalog string so a
        // translator can reorder it; the English singular is a plural variant.
        // A count of zero is not a sentence: "0 workouts could not be read"
        // reads as a finding, and there is none.
        if report.routeWindowMismatchCount > 0 {
            lines.append(studioLocalized(
                "\(report.routeWindowMismatchCount) runs imported without a map because their route file didn't match the run's time."
            ))
        }
        if report.trimmedRouteCount > 0 {
            lines.append(studioLocalized(
                "\(report.trimmedRouteCount) runs had their route trimmed to match the run's recorded time."
            ))
        }
        let unreadableRouteCount = report.importedWithoutRouteCount - report.routeWindowMismatchCount
        if unreadableRouteCount > 0 {
            lines.append(studioLocalized(
                "\(unreadableRouteCount) runs have no route, because their route files could not be read."
            ))
        }
        if report.alreadyInLibraryCount > 0 {
            lines.append(studioLocalized("\(report.alreadyInLibraryCount) runs were already in your library."))
        }
        if report.failedCount > 0 {
            lines.append(studioLocalized("\(report.failedCount) workouts could not be read from the export."))
        }
        if report.discardedCount > 0 {
            lines.append(studioLocalized(
                "\(report.discardedCount) workouts were ready to import but not saved, because the pass did not finish. Your library was left unchanged."
            ))
        }
        if report.droppedWorkoutCount > 0 {
            lines.append(studioLocalized(
                "The export describes \(report.droppedWorkoutCount) workouts this import cannot read, because their recorded dates are missing or unreadable. They are not offered here."
            ))
        }
        if report.unmatchedRouteReferenceCount > 0 {
            lines.append(studioLocalized(
                "\(report.unmatchedRouteReferenceCount) workouts name a route file the archive does not contain."
            ))
        }
        self.lines = lines
    }
}
