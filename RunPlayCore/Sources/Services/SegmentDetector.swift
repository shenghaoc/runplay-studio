import Foundation

/// Detects notable segments and personal-record windows using cumulative
/// distance.
///
/// The fastest windows and the records count elapsed time, like a race clock.
/// The slowest kilometre and the elevation windows count active time
/// (`SegmentType.clock`). Windows may span recording gaps, but elevation never
/// connects points from different route segments.
///
/// One pass makes seven pace searches and one elevation search. Each search
/// slides a window of fixed length along the timeline and keeps its best
/// position.
public struct SegmentDetector {

    /// The segment highlights of a workout, with the default policy.
    public static func detectSegments(from workout: RunWorkout) -> [SegmentHighlight] {
        (try? detectSegmentsAndPersonalRecords(
            from: workout,
            context: WorkoutAnalysisContext(workout: workout),
            policy: .runningDefault,
            isCancelled: { false }
        ))?.segments ?? []
    }

    /// Result of one detection pass: the five segment highlights and the
    /// fixed-distance record windows.
    struct DetectionResult {
        let segments: [SegmentHighlight]
        let records: [PersonalRecordWindow]
    }

    static func detectSegmentsAndPersonalRecords(
        from workout: RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> DetectionResult {
        let timeline = context.timeline

        // Distance-window segments and personal-record windows are both
        // distance-domain: every search slides a fixed-metre window along
        // cumulative route distance. A route-less workout — including an Apple
        // Health export run carrying summary and heart rate — has no distance
        // domain to slide along, so it yields no segments and no windows.
        //
        // `hasRoute` is implied by the two-point minimum below and is stated
        // first so this is the segment detector's explicit route-less decision
        // rather than an emergent consequence of a point-count floor.
        //
        // The result is a *present, empty* set, not the `nil` backfill marker:
        // record computation ran and attempted no window, which is the truth.
        guard workout.hasRoute, workout.routePoints.count >= 2 else {
            return DetectionResult(segments: [], records: [])
        }

        let search = Search(timeline: timeline, routePointCount: workout.routePoints.count)
        var segments: [SegmentHighlight] = []
        var records: [PersonalRecordWindow] = []

        for (category, type, priority) in paceSearches {
            if isCancelled() { throw CancellationError() }
            guard let length = category.nominalWindowDistanceMeters else { continue }
            let found = search.paceWindows(ofLength: length, findSlowest: category == .fastest1km)
            if let window = found.fastest {
                let highlight = paceHighlight(window, type: type, timeline: timeline, displayPriority: priority)
                if type != .custom { segments.append(highlight) }
                records.append(recordWindow(for: category, highlight: highlight, pace: window.pace))
            }
            if let window = found.slowest {
                segments.append(paceHighlight(window, type: .slowest1km, timeline: timeline, displayPriority: 3))
            }
        }

        if isCancelled() { throw CancellationError() }
        if let length = elevationWindowLength(timeline: timeline, context: context, policy: policy) {
            let found = search.elevationWindows(ofLength: length, profile: context.elevationProfile, policy: policy)
            segments += [found.climb, found.descent].compactMap { window in
                window.map { elevationHighlight($0, timeline: timeline) }
            }
        }
        if isCancelled() { throw CancellationError() }

        return DetectionResult(
            segments: segments.sorted { $0.displayPriority < $1.displayPriority },
            records: records
        )
    }

    /// The pace searches of one pass, in the order their records are listed.
    /// A `custom` window is a record only; the others are highlights too.
    private static let paceSearches: [(PersonalRecordCategory, SegmentType, displayPriority: Int)] = [
        (.fastest400m, .fastest400m, 1),
        (.fastest1km, .fastest1km, 2),
        (.fastest1mile, .custom, 0),
        (.fastest5km, .custom, 0),
        (.fastest10km, .custom, 0),
        (.fastestHalfMarathon, .custom, 0),
        (.fastestMarathon, .custom, 0),
    ]

    /// Materializes the public record window from a pace highlight.
    private static func recordWindow(
        for category: PersonalRecordCategory,
        highlight: SegmentHighlight,
        pace: Double
    ) -> PersonalRecordWindow {
        PersonalRecordWindow(
            category: category,
            startDistanceMeters: highlight.startDistanceMeters,
            endDistanceMeters: highlight.endDistanceMeters,
            startElapsedSeconds: highlight.startElapsedSeconds,
            endElapsedSeconds: highlight.endElapsedSeconds,
            elapsedSeconds: highlight.durationSeconds,
            paceSecondsPerKilometer: pace,
            averageHeartRateBPM: highlight.averageHeartRate,
            sourcePointRange: highlight.sourcePointRange
        )
    }

    // MARK: - Search

    /// How far apart the starts of two neighbouring pace windows are. A best
    /// effort can start anywhere, and a window that starts d metres off it
    /// covers d metres of the slower running around it.
    static let paceSearchStepMeters = 10.0

    /// A window that one search kept.
    private struct Window {
        let startDistance: Double
        let endDistance: Double
        let range: WorkoutTimeline.DistanceRange
        /// The window's time on the clock its pace uses.
        var seconds = 0.0
        var pace = 0.0
        /// Metres climbed, or metres descended as a negative number.
        var elevationDelta = 0.0
    }

    /// Slides windows along one timeline. No search makes more window
    /// evaluations than the route's budget, whatever the route's length.
    private struct Search {
        let timeline: WorkoutTimeline
        let routePointCount: Int

        /// A step that keeps one search inside the evaluation budget.
        private func boundedStep(_ preferredStep: Double) -> Double {
            RouteAnalysisBudget.boundedStep(
                preferredStep: preferredStep,
                distanceSpan: timeline.totalDistanceMeters - timeline.startDistanceMeters,
                routePointCount: routePointCount
            )
        }

        /// Calls `evaluate` for each window of `length` metres, `step` metres
        /// apart, until it returns false.
        private func forEachWindow(
            ofLength length: Double, step: Double, _ evaluate: (Double, Double) -> Bool
        ) {
            guard length > 0, step > 0 else { return }
            let total = timeline.totalDistanceMeters
            let maximumEvaluations = RouteAnalysisBudget.maximumEvaluations(forRoutePointCount: routePointCount)
            var start = timeline.startDistanceMeters
            var evaluations = 0
            while start + length <= total, evaluations < maximumEvaluations {
                evaluations += 1
                guard evaluate(start, start + length) else { return }
                start += step
            }
        }

        /// The fastest window on the elapsed clock, like a race clock, and on
        /// request the slowest on the active clock: on the elapsed clock the
        /// slowest would always be the one with the longest rest.
        func paceWindows(ofLength length: Double, findSlowest: Bool) -> (fastest: Window?, slowest: Window?) {
            var fastest: Window?
            var slowest: Window?
            forEachWindow(ofLength: length, step: boundedStep(paceSearchStepMeters)) { start, end in
                guard let range = timeline.distanceRange(from: start, to: end) else { return false }
                if let pace = SegmentDetector.pace(seconds: range.elapsedSeconds, from: start, to: end),
                   pace < fastest?.pace ?? .infinity {
                    fastest = Window(
                        startDistance: start, endDistance: end, range: range,
                        seconds: range.elapsedSeconds, pace: pace
                    )
                }
                if findSlowest,
                   let pace = SegmentDetector.pace(seconds: range.activeSeconds, from: start, to: end),
                   pace > slowest?.pace ?? 0 {
                    slowest = Window(
                        startDistance: start, endDistance: end, range: range,
                        seconds: range.activeSeconds, pace: pace
                    )
                }
                return true
            }
            return (fastest, slowest)
        }

        /// The windows with the most climb and the most descent. A window
        /// counts only when it lies in one run of reliable elevation.
        func elevationWindows(
            ofLength length: Double, profile: ElevationProfile, policy: RouteQualityPolicy
        ) -> (climb: Window?, descent: Window?) {
            let preferredStep = max(
                policy.elevationHighlightMinimumStepMeters,
                length / Double(policy.elevationHighlightStepsPerWindow)
            )
            var climb: Window?
            var descent: Window?
            forEachWindow(ofLength: length, step: boundedStep(preferredStep)) { start, end in
                guard profile.hasContinuousReliableElevation(from: start, to: end),
                      let change = profile.change(from: start, to: end)
                else { return true }
                let isBiggestClimb = change.ascentMeters > climb?.elevationDelta ?? 0
                let isBiggestDescent = -change.descentMeters < descent?.elevationDelta ?? 0
                guard isBiggestClimb || isBiggestDescent,
                      let range = timeline.distanceRange(from: start, to: end)
                else { return true }
                if isBiggestClimb {
                    climb = Window(
                        startDistance: start, endDistance: end, range: range, elevationDelta: change.ascentMeters
                    )
                }
                if isBiggestDescent {
                    descent = Window(
                        startDistance: start, endDistance: end, range: range, elevationDelta: -change.descentMeters
                    )
                }
                return true
            }
            return (climb, descent)
        }
    }

    /// The length of the climb and descent window, or nil when the route has
    /// no meaningful elevation or is shorter than the shortest window.
    private static func elevationWindowLength(
        timeline: WorkoutTimeline, context: WorkoutAnalysisContext, policy: RouteQualityPolicy
    ) -> Double? {
        guard context.elevationProfile.hasMeaningfulElevation,
              timeline.totalDistanceMeters >= policy.elevationHighlightMinimumWindowMeters
        else { return nil }
        return max(
            policy.elevationHighlightMinimumWindowMeters,
            min(
                policy.elevationHighlightMaximumWindowMeters,
                timeline.totalDistanceMeters * policy.elevationHighlightWindowRouteFraction
            )
        )
    }

    /// The pace of a window that took `seconds`, in seconds per kilometre.
    /// Nil when the window has no time or no length, or when the pace is
    /// outside 2:00 to 20:00 per kilometre.
    private static func pace(seconds: Double, from startDistance: Double, to endDistance: Double) -> Double? {
        // This is the rounded distance between the boundaries, not the
        // nominal window length.
        let distance = endDistance - startDistance
        guard distance > 0, seconds > 0 else { return nil }
        let pace = (seconds / distance) * 1000
        guard pace.isFinite, (120...1200).contains(pace) else { return nil }
        return pace
    }

    // MARK: - Highlights

    private static func paceHighlight(
        _ window: Window,
        type: SegmentType,
        timeline: WorkoutTimeline,
        displayPriority: Int
    ) -> SegmentHighlight {
        SegmentHighlight(
            type: type,
            title: type.canonicalTitle,
            subtitle: formatPace(window.pace),
            startDistanceMeters: window.startDistance,
            endDistanceMeters: window.endDistance,
            startElapsedSeconds: window.range.start.elapsedSeconds,
            endElapsedSeconds: window.range.end.elapsedSeconds,
            durationSeconds: window.seconds,
            distanceMeters: window.endDistance - window.startDistance,
            paceSecondsPerKilometer: window.pace,
            elevationDeltaMeters: timeline.signedElevationChange(from: window.startDistance, to: window.endDistance),
            averageHeartRate: timeline.averageHeartRate(from: window.startDistance, to: window.endDistance),
            averagePowerWatts: timeline.averagePower(from: window.startDistance, to: window.endDistance),
            sourcePointRange: window.range.sourcePointRange,
            displayPriority: displayPriority
        )
    }

    private static func elevationHighlight(_ window: Window, timeline: WorkoutTimeline) -> SegmentHighlight {
        let ascending = window.elevationDelta > 0
        let type: SegmentType = ascending ? .biggestClimb : .biggestDescent
        return SegmentHighlight(
            type: type,
            title: type.canonicalTitle,
            subtitle: "\(abs(window.elevationDelta).fixedPointText(fractionDigits: 0)) m \(ascending ? "↑" : "↓")",
            startDistanceMeters: window.startDistance,
            endDistanceMeters: window.endDistance,
            startElapsedSeconds: window.range.start.elapsedSeconds,
            endElapsedSeconds: window.range.end.elapsedSeconds,
            durationSeconds: window.range.activeSeconds,
            distanceMeters: window.endDistance - window.startDistance,
            elevationDeltaMeters: window.elevationDelta,
            averageHeartRate: timeline.averageHeartRate(from: window.startDistance, to: window.endDistance),
            averagePowerWatts: timeline.averagePower(from: window.startDistance, to: window.endDistance),
            sourcePointRange: window.range.sourcePointRange,
            displayPriority: ascending ? 4 : 5
        )
    }

    /// The stored subtitle is persisted with the workout, so it is formatted
    /// in a fixed locale; `SegmentHighlight.displaySubtitle` localizes it.
    private static func formatPace(_ paceSeconds: Double) -> String {
        DisplayFormatter.formatPace(paceSeconds, locale: storageLocale)
    }

    private static let storageLocale = Locale(identifier: "en_US_POSIX")
}
