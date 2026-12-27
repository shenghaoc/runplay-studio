import Foundation

/// Why an Apple Health workout candidate is or is not imported.
public enum AppleHealthCandidateStatus: String, Codable, Hashable, Sendable, CaseIterable {
    /// Overlaps no library run and no better run of the export.
    case ready
    /// The window matches a library run's exactly: same start and same end.
    case duplicate
    /// The window overlaps a library run's, or matches or overlaps that of a
    /// better run of the same export.
    case possibleDuplicate
}

/// The time window of a run already in the library.
///
/// Only the window is carried: a stored run and an incoming workout are compared
/// by when they happened, so the two instants are the whole test. Holding a full
/// `RunWorkout` here would pin the library in memory for as long as a review
/// sheet is open, which this type exists to avoid.
public struct AppleHealthLibraryRunWindow: Hashable, Sendable {

    /// Whole seconds since the Unix epoch, in UTC.
    public var startSeconds: Int64
    /// Whole seconds since the Unix epoch, in UTC.
    public var endSeconds: Int64

    public init(startSeconds: Int64, endSeconds: Int64) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }

    /// The window of a run already in the library.
    ///
    /// The start is the library's canonical one: the recorded start, or else the
    /// first route point's timestamp, which is what a run imported without a
    /// recorded start is dated by everywhere else.
    ///
    /// Returns `nil` when the snapshot carries no usable start, or an end that
    /// does not follow it. Inventing a window for such a run would flag
    /// unrelated workouts as duplicates, so a run that cannot state when it
    /// happened is compared against nothing rather than against a guess.
    ///
    /// A missing end falls back to the start plus the summary's elapsed time,
    /// which is the same span every other consumer derives from those two
    /// fields. The result is rounded to whole seconds because that is the
    /// resolution both sides of the comparison are recorded at.
    public init?(workout: WorkoutSummary) {
        guard let start = WorkoutLibraryEntry.canonicalStartDate(for: workout) else { return nil }
        let startSeconds = Int64(start.timeIntervalSince1970.rounded())

        let end: Date
        if let endDate = workout.metadata.endDate {
            end = endDate
        } else {
            let elapsed = workout.summary.totalElapsedSeconds
            guard elapsed.isFinite, elapsed >= 0 else { return nil }
            end = start.addingTimeInterval(elapsed)
        }
        let endSeconds = Int64(end.timeIntervalSince1970.rounded())
        guard endSeconds >= startSeconds else { return nil }

        self.init(startSeconds: startSeconds, endSeconds: endSeconds)
    }

    /// The windows of every library run that can state one, for a duplicate scan.
    ///
    /// Order follows the input and runs that cannot state a window are dropped,
    /// so the caller can compare counts without matching up indices.
    public static func windows(for workouts: [WorkoutSummary]) -> [AppleHealthLibraryRunWindow] {
        workouts.compactMap(AppleHealthLibraryRunWindow.init(workout:))
    }
}

/// One workout the export offers for import, with everything the review needs.
///
/// Deliberately not a `RunWorkout`: a candidate has no route points and no
/// analysis. It carries the workout's window, its source-reported statistics,
/// the archive path of its route if it has one, and the heart rate the scan
/// already joined to that window.
public struct AppleHealthWorkoutCandidate: Identifiable, Hashable, Sendable {

    /// Stable identity within one export.
    ///
    /// Content-derived plus the workout's ordinal, never the ordinal alone and
    /// never the route path. Two workouts in one export can share a window and
    /// an activity type, and only the ordinal separates them; conversely one
    /// route path is shared by two workouts in the measured export, so a path is
    /// not an identity and must not be used as one.
    public let id: String

    /// Zero-based ordinal in document order. Display order follows this.
    public let sourceIndex: Int

    /// The workout's own reported window.
    public var window: AppleHealthWorkoutWindow

    /// `WorkoutStatistics` rows, carried verbatim.
    public var statistics: [AppleHealthWorkoutStatistic]

    /// Archive-relative path of this workout's route file, when it names one.
    public var routeArchivePath: String?

    /// True when the workout names a route file the archive cannot supply: no
    /// regular file at that path, exactly or unambiguously ignoring case.
    ///
    /// Set by the archive scan, the only reader that sees the archive's entries.
    /// A candidate built from the export document alone leaves it false.
    public var isRouteFileMissing: Bool

    /// Heart rate the scan joined to this window, and nothing else.
    public var heartRate: [AppleHealthHeartRateReading]

    /// Distance the export itself reports for this workout, in meters.
    ///
    /// Nil when the workout carries no distance statistic, or one whose unit is
    /// not recognized. A route-less workout's only distance is this value.
    public var sourceDistanceMeters: Double?

    public var status: AppleHealthCandidateStatus

    public init(
        id: String,
        sourceIndex: Int,
        window: AppleHealthWorkoutWindow,
        statistics: [AppleHealthWorkoutStatistic] = [],
        routeArchivePath: String? = nil,
        isRouteFileMissing: Bool = false,
        heartRate: [AppleHealthHeartRateReading] = [],
        sourceDistanceMeters: Double? = nil,
        status: AppleHealthCandidateStatus = .ready
    ) {
        self.id = id
        self.sourceIndex = sourceIndex
        self.window = window
        self.statistics = statistics
        self.routeArchivePath = routeArchivePath
        self.isRouteFileMissing = isRouteFileMissing
        self.heartRate = heartRate
        self.sourceDistanceMeters = sourceDistanceMeters
        self.status = status
    }

    /// Whether this candidate names a route file the archive can supply.
    ///
    /// This is the route-presence decision for a candidate, named for the same
    /// predicate the rest of the app uses. A candidate knows the archive path of
    /// its route, if it has one, and that reference is what decides whether its
    /// distance is derived from a route or taken from the export's own totals.
    /// A named file the archive cannot supply is no route: the run imports
    /// without one.
    public var hasRoute: Bool { routeArchivePath != nil && !isRouteFileMissing }

    /// Whether this candidate names a route file the archive cannot supply.
    public var namesMissingRouteFile: Bool { routeArchivePath != nil && isRouteFileMissing }

    /// Where this candidate's distance and duration come from.
    ///
    /// A route-less candidate has no coordinates to measure, so its only
    /// distance is the one the export reported; a routed one is measured from
    /// its route like every other routed workout.
    public var distanceProvenance: SummaryDistanceProvenance {
        hasRoute ? .gpsDerived : .sourceReported
    }

}

/// Turns a streaming scan into the candidate list a review can act on.
///
/// The heart-rate join is not repeated here: the scan already attached to each
/// workout the readings that overlap its window, using its own bounded index, so
/// a candidate carries that result and this builder adds no second path to
/// heart rate.
public enum AppleHealthWorkoutCandidateBuilder {

    /// The statistic type that carries a run's own distance. Only running
    /// workouts become candidates, so a cycling or swimming distance row a run
    /// happens to carry is not its distance.
    private static let distanceStatisticType = "HKQuantityTypeIdentifierDistanceWalkingRunning"

    /// Build running candidates, all of them `.ready`.
    ///
    /// The running activity identifier is kept regardless of route presence or
    /// indoor metadata. Unknown and non-running identifiers are not runs. The
    /// parser continues to expose every activity type.
    public static func candidates(
        from scan: AppleHealthExportScan
    ) -> [AppleHealthWorkoutCandidate] {
        // Keep the document ordinal, so filtering cannot change identity.
        scan.workouts.enumerated().compactMap { index, workout in
            workout.window.activityType == AppleHealthExportParser.runningActivityType
                ? makeCandidate(workout, index: index) : nil
        }
    }

    /// Flag the candidates an import must leave out, and return how many stored
    /// values the lookups read.
    ///
    /// The library comes first: a run that matches a stored one is a duplicate,
    /// and a run that overlaps one is a possible duplicate. An export can also
    /// hold one run several times, for example from a watch and from an app. Of
    /// the remaining runs that match or overlap each other, the best is kept:
    /// one with a route, then one with heart rate, then the longer, then the
    /// first in the export. The others are possible duplicates, because the
    /// library holds none of them yet.
    ///
    /// Call this after `isRouteFileMissing` is set, because `hasRoute` needs it.
    ///
    /// An export is untrusted and can hold tens of thousands of runs that all
    /// overlap, so no pair is compared. Each run costs a few lookups in a
    /// `WindowIndex`. The count is returned so a test can show that.
    @discardableResult
    static func flagDuplicates(
        in candidates: inout [AppleHealthWorkoutCandidate],
        existingLibraryRuns: [AppleHealthLibraryRunWindow]
    ) -> Int {
        let windows = candidates.map {
            AppleHealthLibraryRunWindow(startSeconds: $0.window.startSeconds, endSeconds: $0.window.endSeconds)
        }
        var stored = WindowIndex(starts: existingLibraryRuns.map(\.startSeconds))
        for run in existingLibraryRuns { stored.insert(run) }
        for (index, window) in windows.enumerated() {
            if stored.contains(window) {
                candidates[index].status = .duplicate
            } else if stored.overlaps(window) {
                candidates[index].status = .possibleDuplicate
            }
        }

        let bestFirst = candidates.indices.filter { candidates[$0].status == .ready }.sorted {
            let (lhs, rhs) = (candidates[$0], candidates[$1])
            if lhs.hasRoute != rhs.hasRoute { return lhs.hasRoute }
            if lhs.heartRate.isEmpty != rhs.heartRate.isEmpty { return rhs.heartRate.isEmpty }
            let lhsLength = windows[$0].endSeconds - windows[$0].startSeconds
            let rhsLength = windows[$1].endSeconds - windows[$1].startSeconds
            return lhsLength == rhsLength ? $0 < $1 : lhsLength > rhsLength
        }
        var kept = WindowIndex(starts: bestFirst.map { windows[$0].startSeconds })
        for index in bestFirst {
            if kept.contains(windows[index]) || kept.overlaps(windows[index]) {
                candidates[index].status = .possibleDuplicate
            } else {
                kept.insert(windows[index])
            }
        }
        return stored.reads + kept.reads
    }

    /// Windows that can be asked whether another window overlaps one of them.
    ///
    /// Two windows overlap when each starts before the other ends. Overlap is
    /// strict: a window that merely touches another's edge is adjacent, not
    /// overlapping. The export records back-to-back workouts that share a
    /// boundary second, and counting that as a duplicate would flag ordinary
    /// consecutive runs.
    private struct WindowIndex {
        /// Every start that can be inserted, ascending.
        private let starts: [Int64]
        /// A Fenwick tree over `starts`: the latest inserted end of any prefix.
        private var latestEnds: [Int64]
        private var windows: Set<AppleHealthLibraryRunWindow> = []
        private(set) var reads = 0

        init(starts: [Int64]) {
            self.starts = starts.sorted()
            latestEnds = Array(repeating: .min, count: starts.count + 1)
        }

        func contains(_ window: AppleHealthLibraryRunWindow) -> Bool { windows.contains(window) }

        mutating func insert(_ window: AppleHealthLibraryRunWindow) {
            windows.insert(window)
            var node = startCount(before: window.startSeconds) + 1
            while node < latestEnds.count {
                reads += 1
                latestEnds[node] = max(latestEnds[node], window.endSeconds)
                node += node & -node
            }
        }

        /// One of the windows that start before `window` ends overlaps it when
        /// the latest end among them comes after `window` starts.
        mutating func overlaps(_ window: AppleHealthLibraryRunWindow) -> Bool {
            var node = startCount(before: window.endSeconds)
            while node > 0 {
                reads += 1
                if latestEnds[node] > window.startSeconds { return true }
                node -= node & -node
            }
            return false
        }

        private mutating func startCount(before seconds: Int64) -> Int {
            var low = 0
            var high = starts.count
            while low < high {
                let mid = low + (high - low) / 2
                reads += 1
                if starts[mid] < seconds {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            return low
        }
    }

    private static func makeCandidate(
        _ workout: AppleHealthExportScan.WorkoutEntry,
        index: Int
    ) -> AppleHealthWorkoutCandidate {
        AppleHealthWorkoutCandidate(
            id: identity(window: workout.window, index: index),
            sourceIndex: index,
            window: workout.window,
            statistics: workout.statistics,
            routeArchivePath: workout.routeArchivePath,
            heartRate: workout.heartRate,
            sourceDistanceMeters: distance(from: workout.statistics)
        )
    }

    private static func identity(window: AppleHealthWorkoutWindow, index: Int) -> String {
        "\(window.startSeconds)-\(window.endSeconds)-\(window.activityType)-\(index)"
    }

    /// The first distance statistic the export reports for the workout.
    ///
    /// First rather than summed: if an export ever carried two distance rows for
    /// one workout they would describe the same distance, and adding them would
    /// double it.
    private static func distance(
        from statistics: [AppleHealthWorkoutStatistic]
    ) -> Double? {
        for statistic in statistics where statistic.type == distanceStatisticType {
            guard let sum = statistic.sum, sum.isFinite else { continue }
            // A negative sum is no distance, and a huge finite one can overflow to
            // infinity in the conversion, so the converted value is checked too.
            guard let meters = meters(from: sum, unit: statistic.unit),
                  meters.isFinite, meters >= 0 else { continue }
            return meters
        }
        return nil
    }

    /// Convert a reported distance to meters, or nil for a unit this does not know.
    ///
    /// An unrecognized unit is refused rather than assumed: reading a mile as a
    /// kilometer would understate the distance by a third, and a wrong number is
    /// worse than no number.
    private static func meters(from value: Double, unit: String?) -> Double? {
        switch unit?.lowercased() {
        case "km": return value * 1_000
        case "m": return value
        case "mi": return value * 1_609.344
        default: return nil
        }
    }
}
