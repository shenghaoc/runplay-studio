import Foundation

/// Detects notable segments and personal-record windows using cumulative
/// distance.
///
/// Fastest and slowest windows use active pace. Windows may span recording
/// gaps, but elevation never connects points from different route segments.
///
/// The `SegmentDetection` kernel selects at most ten winning distance windows — the five
/// segment highlights plus five fixed-distance personal-record windows —
/// through one bulk kernel call per detection pass. Swift retains public
/// highlight and record materialization, UUIDs, titles, subtitles, final
/// range metadata, HR averages, and cancellation.
public struct SegmentDetector {

    public static func detectSegments(from workout: RunWorkout) -> [SegmentHighlight] {
        detectSegments(from: workout, context: WorkoutAnalysisContext(workout: workout))
    }

    public static func detectSegments(
        from workout: RunWorkout,
        timeline: WorkoutTimeline
    ) -> [SegmentHighlight] {
        detectSegments(
            from: workout,
            context: WorkoutAnalysisContext(
                timeline: timeline,
                elevationProfile: ElevationProfile(routePoints: workout.routePoints)
            )
        )
    }

    public static func detectSegments(
        from workout: RunWorkout,
        context: WorkoutAnalysisContext
    ) -> [SegmentHighlight] {
        (try? detectSegmentsAndPersonalRecords(
            from: workout,
            context: context,
            policy: .runningDefault,
            isCancelled: { false }
        ))?.segments ?? []
    }

    /// Computes the best fixed-distance personal-record windows for one
    /// workout. Convenience for callers (such as the library backfill) that
    /// only need records; it shares the same single kernel call per pass.
    public static func detectPersonalRecords(
        from workout: RunWorkout,
        context: WorkoutAnalysisContext
    ) -> WorkoutPersonalRecords {
        let records = (try? detectSegmentsAndPersonalRecords(
            from: workout,
            context: context,
            policy: .runningDefault,
            isCancelled: { false }
        ))?.records ?? []
        return WorkoutPersonalRecords(windows: records)
    }

    /// Segment-only throwing entry retained for parity tests and benchmarks.
    /// Delegates to the combined pass, so a call remains exactly one kernel
    /// detection invocation.
    static func detectSegments(
        from workout: RunWorkout,
        context: WorkoutAnalysisContext,
        policy: RouteQualityPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> [SegmentHighlight] {
        try detectSegmentsAndPersonalRecords(
            from: workout,
            context: context,
            policy: policy,
            isCancelled: isCancelled
        ).segments
    }

    /// Result of one detection pass: the five segment highlights and the
    /// fixed-distance record windows, both produced by one kernel call.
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
        let points = workout.routePoints
        let timeline = context.timeline
        let elevationProfile = context.elevationProfile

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
        guard workout.hasRoute, points.count >= 2 else {
            return DetectionResult(segments: [], records: [])
        }

        // Build search configuration from policy
        let config = searchConfiguration(
            points: points,
            timeline: timeline,
            elevationProfile: elevationProfile,
            policy: policy
        )

        // One kernel call
        let candidates = try searchWindows(
            points: points,
            timeline: timeline,
            elevationProfile: elevationProfile,
            configuration: config,
            cancellationCheckStride: max(1, policy.cancellationCheckStride),
            isCancelled: isCancelled
        )

        // Finalize candidates in Swift
        var segments: [SegmentHighlight] = []
        var records: [PersonalRecordWindow] = []

        for candidate in candidates {
            if isCancelled() { throw CancellationError() }
            finalize(
                candidate, context: context, timeline: timeline, segments: &segments, records: &records
            )
        }

        return DetectionResult(
            segments: segments.sorted { $0.displayPriority < $1.displayPriority },
            records: records
        )
    }

    /// The distance-window searches of one route in one `SegmentDetection`
    /// kernel call: at most one candidate per window kind, in the kernel's
    /// emission order. Cancellation is checked while the samples are built and
    /// before and after the call, never inside it.
    static func searchWindows(
        points: [RoutePoint],
        timeline: WorkoutTimeline,
        elevationProfile: ElevationProfile,
        configuration: SegmentDetectionConfiguration,
        cancellationCheckStride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws -> [SegmentDetectionCandidate] {
        guard points.count <= WorkoutImportResourceLimits.maxRoutePointCount else {
            throw SegmentDetectionError.resourceLimit
        }
        guard points.count > 1 else { return [] }
        let samples = try searchSamples(
            points: points, timeline: timeline, elevationProfile: elevationProfile,
            cancellationCheckStride: cancellationCheckStride, isCancelled: isCancelled
        )

        if isCancelled() { throw CancellationError() }
        let result: SegmentDetectionResult
        do {
            result = try SegmentDetection.search(samples.span, configuration: configuration)
        } catch {
            if isCancelled() { throw CancellationError() }
            throw error
        }
        if isCancelled() { throw CancellationError() }
        return (0..<result.candidateCount).map { result.candidates[$0] }
    }

    /// One kernel sample per route point, from the timeline and elevation
    /// snapshots. Continuity groups and reliable runs are compacted to 0-based
    /// identifiers in route order; -1 marks a sample in no reliable run.
    private static func searchSamples(
        points: [RoutePoint],
        timeline: WorkoutTimeline,
        elevationProfile: ElevationProfile,
        cancellationCheckStride: Int,
        isCancelled: @Sendable () -> Bool
    ) throws -> [SegmentDetectionSample] {
        let count = points.count
        let timelineSnapshot = timeline.segmentDetectionSnapshot()
        let elevationSnapshot = elevationProfile.segmentDetectionSnapshot()
        try validateAlignment(timelineSnapshot, elevationSnapshot, count: count)

        var samples: [SegmentDetectionSample] = []
        samples.reserveCapacity(count)
        var compactGroup: Int32 = 0
        var previousRouteSegment: Int?
        var reliableRuns = ReliableRunCompactor()

        for index in 0..<count {
            if index.isMultiple(of: cancellationCheckStride), isCancelled() {
                throw CancellationError()
            }
            let segment = points[index].routeSegmentIndex
            if let previous = previousRouteSegment, segment != previous {
                compactGroup += 1
            }
            previousRouteSegment = segment
            let reliableRun = reliableRuns.compactIdentifier(for: elevationSnapshot.reliableRunIdentifiers[index])

            var sample = SegmentDetectionSample()
            sample.distance = timelineSnapshot.distancesMeters[index]
            sample.elapsed = timelineSnapshot.elapsedSeconds[index]
            sample.active = timelineSnapshot.activeSeconds[index]
            sample.ascent = elevationSnapshot.cumulativeAscentMeters[index]
            sample.descent = elevationSnapshot.cumulativeDescentMeters[index]
            sample.reliableCount = elevationSnapshot.reliableIntervalCounts[index]
            sample.continuityGroup = compactGroup
            sample.reliableRun = reliableRun
            samples.append(sample)
        }
        return samples
    }

    /// Every timeline and elevation snapshot array has one entry per route point.
    private static func validateAlignment(
        _ timelineSnapshot: WorkoutTimeline.WorkoutTimelineSegmentDetectionSnapshot,
        _ elevationSnapshot: ElevationProfile.ElevationSegmentDetectionSnapshot,
        count: Int
    ) throws {
        guard timelineSnapshot.distancesMeters.count == count,
              timelineSnapshot.elapsedSeconds.count == count,
              timelineSnapshot.activeSeconds.count == count,
              elevationSnapshot.cumulativeAscentMeters.count == count,
              elevationSnapshot.cumulativeDescentMeters.count == count,
              elevationSnapshot.reliableIntervalCounts.count == count,
              elevationSnapshot.reliableRunIdentifiers.count == count
        else {
            throw SegmentDetectionError.invalidInputContract
        }
    }

    /// Compact 0-based reliable run identifiers in route order; -1 marks a
    /// sample in no reliable run.
    private struct ReliableRunCompactor {
        private var compactReliableRun: Int32 = 0
        // Kept across samples in no reliable run: a missing elevation interval
        // separates runs, so the next reliable run advances the identifier.
        private var previousRawReliableRun: Int?

        mutating func compactIdentifier(for rawRun: Int?) -> Int32 {
            guard let raw = rawRun else { return -1 }
            if let previous = previousRawReliableRun, raw != previous {
                compactReliableRun += 1
            }
            previousRawReliableRun = raw
            return compactReliableRun
        }
    }

    /// Finalizes one kernel candidate into its segment highlight, its
    /// personal-record window, or both.
    private static func finalize(
        _ candidate: SegmentDetectionCandidate,
        context: WorkoutAnalysisContext,
        timeline: WorkoutTimeline,
        segments: inout [SegmentHighlight],
        records: inout [PersonalRecordWindow]
    ) {
        // #lizard forgives(cyclomatic_complexity): an exhaustive mapping from
        // each kernel candidate kind to the highlight and record it finalizes.
        switch candidate.kind {
        case .fastest400m:
            if let highlight = finalizePaceCandidate(
                candidate,
                type: .fastest400m,
                timeline: timeline,
                displayPriority: 1
            ) {
                segments.append(highlight)
                if let window = recordWindow(
                    for: .fastest400m,
                    highlight: highlight
                ) {
                    records.append(window)
                }
            }
        case .fastest1km:
            if let highlight = finalizePaceCandidate(
                candidate,
                type: .fastest1km,
                timeline: timeline,
                displayPriority: 2
            ) {
                segments.append(highlight)
                if let window = recordWindow(
                    for: .fastest1km,
                    highlight: highlight
                ) {
                    records.append(window)
                }
            }
        case .slowest1km:
            if let highlight = finalizePaceCandidate(
                candidate,
                type: .slowest1km,
                timeline: timeline,
                displayPriority: 3
            ) {
                segments.append(highlight)
            }
        case .biggestClimb:
            if let highlight = finalizeElevationCandidate(
                candidate,
                ascending: true,
                context: context,
                timeline: timeline,
                displayPriority: 4
            ) {
                segments.append(highlight)
            }
        case .biggestDescent:
            if let highlight = finalizeElevationCandidate(
                candidate,
                ascending: false,
                context: context,
                timeline: timeline,
                displayPriority: 5
            ) {
                segments.append(highlight)
            }
        case .fastestOneMile:
            appendRecordWindow(
                for: .fastest1mile,
                candidate: candidate,
                timeline: timeline,
                into: &records
            )
        case .fastest5km:
            appendRecordWindow(
                for: .fastest5km,
                candidate: candidate,
                timeline: timeline,
                into: &records
            )
        case .fastest10km:
            appendRecordWindow(
                for: .fastest10km,
                candidate: candidate,
                timeline: timeline,
                into: &records
            )
        case .fastestHalfMarathon:
            appendRecordWindow(
                for: .fastestHalfMarathon,
                candidate: candidate,
                timeline: timeline,
                into: &records
            )
        case .fastestMarathon:
            appendRecordWindow(
                for: .fastestMarathon,
                candidate: candidate,
                timeline: timeline,
                into: &records
            )
        }
    }

    /// Revalidates one record candidate through the timeline and
    /// materializes the public window model.
    private static func appendRecordWindow(
        for category: PersonalRecordCategory,
        candidate: SegmentDetectionCandidate,
        timeline: WorkoutTimeline,
        into records: inout [PersonalRecordWindow]
    ) {
        guard let highlight = finalizePaceCandidate(
            candidate,
            type: .custom,
            timeline: timeline,
            displayPriority: 0
        ) else {
            return
        }
        guard let window = recordWindow(
            for: category,
            highlight: highlight
        ) else {
            return
        }
        records.append(window)
    }

    /// Materializes the public record window from a finalized pace highlight.
    /// Returns `nil` without a pace rather than substituting one: a zero would
    /// be a 0 s/km effort that wins every later comparison in the library.
    private static func recordWindow(
        for category: PersonalRecordCategory,
        highlight: SegmentHighlight
    ) -> PersonalRecordWindow? {
        guard let pace = highlight.paceSecondsPerKilometer else { return nil }
        return PersonalRecordWindow(
            category: category,
            startDistanceMeters: highlight.startDistanceMeters,
            endDistanceMeters: highlight.endDistanceMeters,
            startElapsedSeconds: highlight.startElapsedSeconds,
            endElapsedSeconds: highlight.endElapsedSeconds,
            activeSeconds: highlight.durationSeconds,
            paceSecondsPerKilometer: pace,
            averageHeartRateBPM: highlight.averageHeartRate,
            sourcePointRange: highlight.sourcePointRange
        )
    }

    // MARK: - Configuration

    // Also used by the segment-detector benchmark, so it measures exactly
    // the production search policy.
    static func searchConfiguration(
        points: [RoutePoint],
        timeline: WorkoutTimeline,
        elevationProfile: ElevationProfile,
        policy: RouteQualityPolicy
    ) -> SegmentDetectionConfiguration {
        let distanceSpan = timeline.totalDistanceMeters - timeline.startDistanceMeters
        let routePointCount = points.count

        // 400m step
        let preferred400Step = min(50.0, 400.0 / 4)
        let bounded400Step = RouteAnalysisBudget.boundedStep(
            preferredStep: preferred400Step,
            distanceSpan: distanceSpan,
            routePointCount: routePointCount
        )

        // 1km step
        let preferred1kmStep = min(50.0, 1_000.0 / 4)
        let bounded1kmStep = RouteAnalysisBudget.boundedStep(
            preferredStep: preferred1kmStep,
            distanceSpan: distanceSpan,
            routePointCount: routePointCount
        )

        // Personal-record windows. One mile is the shortest of the five, and
        // min(50, w/4) is 50 m for it and therefore for every longer window,
        // so one bounded value serves all five searches. `boundedStep` never
        // returns less than distanceSpan / (maximumEvaluations - 1), so each
        // search fits the per-search evaluation budget regardless of window
        // length and the kernel pre-check cannot trip.
        let oneMileDistance = PersonalRecordCategory.fastest1mile.nominalWindowDistanceMeters ?? 0
        let preferredRecordStep = min(50.0, oneMileDistance / 4)
        let boundedRecordStep = RouteAnalysisBudget.boundedStep(
            preferredStep: preferredRecordStep,
            distanceSpan: distanceSpan,
            routePointCount: routePointCount
        )
        let fiveKmDistance = PersonalRecordCategory.fastest5km.nominalWindowDistanceMeters ?? 0
        let tenKmDistance = PersonalRecordCategory.fastest10km.nominalWindowDistanceMeters ?? 0
        let halfMarathonDistance =
            PersonalRecordCategory.fastestHalfMarathon.nominalWindowDistanceMeters ?? 0
        let marathonDistance = PersonalRecordCategory.fastestMarathon.nominalWindowDistanceMeters ?? 0

        // Elevation
        let elevationEnabled = elevationProfile.hasMeaningfulElevation
            && timeline.totalDistanceMeters >= policy.elevationHighlightMinimumWindowMeters

        let elevationWindowDistance: Double
        let elevationStep: Double
        if elevationEnabled {
            elevationWindowDistance = max(
                policy.elevationHighlightMinimumWindowMeters,
                min(
                    policy.elevationHighlightMaximumWindowMeters,
                    timeline.totalDistanceMeters * policy.elevationHighlightWindowRouteFraction
                )
            )
            let preferredElevationStep = max(
                policy.elevationHighlightMinimumStepMeters,
                elevationWindowDistance / Double(policy.elevationHighlightStepsPerWindow)
            )
            elevationStep = RouteAnalysisBudget.boundedStep(
                preferredStep: preferredElevationStep,
                distanceSpan: distanceSpan,
                routePointCount: routePointCount
            )
        } else {
            elevationWindowDistance = 0
            elevationStep = 0
        }

        var configuration = SegmentDetectionConfiguration()
        configuration.fastest400m = .init(400, bounded400Step)
        configuration.oneKilometer = .init(1_000, bounded1kmStep)
        configuration.oneMile = .init(oneMileDistance, boundedRecordStep)
        configuration.fiveKilometers = .init(fiveKmDistance, boundedRecordStep)
        configuration.tenKilometers = .init(tenKmDistance, boundedRecordStep)
        configuration.halfMarathon = .init(halfMarathonDistance, boundedRecordStep)
        configuration.marathon = .init(marathonDistance, boundedRecordStep)
        configuration.minimumPace = 120
        configuration.maximumPace = 1_200
        configuration.elevation = .init(elevationWindowDistance, elevationStep)
        configuration.elevationEnabled = elevationEnabled ? 1 : 0
        configuration.maximumEvaluations = UInt64(
            RouteAnalysisBudget.maximumEvaluations(forRoutePointCount: routePointCount)
        )
        return configuration
    }

    // MARK: - Pace finalization

    private struct WindowEvaluation {
        let range: WorkoutTimeline.DistanceRange
        let pace: Double
        let elevationDelta: Double?
        let averageHeartRate: Double?
        let averagePower: Double?
    }

    private static func finalizePaceCandidate(
        _ candidate: SegmentDetectionCandidate,
        type: SegmentType,
        timeline: WorkoutTimeline,
        displayPriority: Int
    ) -> SegmentHighlight? {
        // Evaluate the winning window to get range and metadata
        guard let result = evaluateWindow(
            timeline: timeline,
            startDistance: candidate.start,
            endDistance: candidate.end
        ) else {
            return nil
        }

        // Verify pace matches the kernel selection within tolerance
        let tolerance = max(1e-9, abs(candidate.value) * 1e-12)
        guard abs(result.pace - candidate.value) <= tolerance else {
            return nil
        }

        let distanceMeters = candidate.end - candidate.start
        return makePaceHighlight(
            type: type,
            result: result,
            startDistance: candidate.start,
            endDistance: candidate.end,
            distanceMeters: distanceMeters,
            displayPriority: displayPriority
        )
    }

    private static func evaluateWindow(
        timeline: WorkoutTimeline,
        startDistance: Double,
        endDistance: Double
    ) -> WindowEvaluation? {
        guard let range = timeline.distanceRange(from: startDistance, to: endDistance) else {
            return nil
        }

        let distance = endDistance - startDistance
        guard distance > 0, range.activeSeconds > 0 else { return nil }
        let pace = (range.activeSeconds / distance) * 1000
        guard pace.isFinite, (120...1200).contains(pace) else { return nil }

        return WindowEvaluation(
            range: range,
            pace: pace,
            elevationDelta: timeline.signedElevationChange(from: startDistance, to: endDistance),
            averageHeartRate: timeline.averageHeartRate(from: startDistance, to: endDistance),
            averagePower: timeline.averagePower(from: startDistance, to: endDistance)
        )
    }

    private static func makePaceHighlight(
        type: SegmentType,
        result: WindowEvaluation,
        startDistance: Double,
        endDistance: Double,
        distanceMeters: Double,
        displayPriority: Int
    ) -> SegmentHighlight {
        SegmentHighlight(
            type: type,
            title: type.canonicalTitle,
            subtitle: formatPace(result.pace),
            startDistanceMeters: startDistance,
            endDistanceMeters: endDistance,
            startElapsedSeconds: result.range.start.elapsedSeconds,
            endElapsedSeconds: result.range.end.elapsedSeconds,
            durationSeconds: result.range.activeSeconds,
            distanceMeters: distanceMeters,
            paceSecondsPerKilometer: result.pace,
            elevationDeltaMeters: result.elevationDelta,
            averageHeartRate: result.averageHeartRate,
            averagePowerWatts: result.averagePower,
            sourcePointRange: result.range.sourcePointRange,
            displayPriority: displayPriority
        )
    }

    // MARK: - Elevation finalization

    private static func finalizeElevationCandidate(
        _ candidate: SegmentDetectionCandidate,
        ascending: Bool,
        context: WorkoutAnalysisContext,
        timeline: WorkoutTimeline,
        displayPriority: Int
    ) -> SegmentHighlight? {
        let elevationProfile = context.elevationProfile

        // Verify continuous reliable elevation
        guard elevationProfile.hasContinuousReliableElevation(
            from: candidate.start,
            to: candidate.end
        ) else {
            return nil
        }

        // Get change from profile and verify against the kernel selection
        guard let change = elevationProfile.change(
            from: candidate.start,
            to: candidate.end
        ) else {
            return nil
        }

        let delta = ascending ? change.ascentMeters : -change.descentMeters
        let tolerance = max(1e-9, abs(candidate.value) * 1e-12)
        guard abs(delta - candidate.value) <= tolerance else {
            return nil
        }
        guard delta != 0 else { return nil }

        // Get timeline range
        guard let range = timeline.distanceRange(
            from: candidate.start,
            to: candidate.end
        ) else {
            return nil
        }

        let type: SegmentType = ascending ? .biggestClimb : .biggestDescent
        return SegmentHighlight(
            type: type,
            title: type.canonicalTitle,
            subtitle: "\(abs(delta).fixedPointText(fractionDigits: 0)) m \(ascending ? "↑" : "↓")",
            startDistanceMeters: candidate.start,
            endDistanceMeters: candidate.end,
            startElapsedSeconds: range.start.elapsedSeconds,
            endElapsedSeconds: range.end.elapsedSeconds,
            durationSeconds: range.activeSeconds,
            distanceMeters: candidate.end - candidate.start,
            elevationDeltaMeters: delta,
            averageHeartRate: timeline.averageHeartRate(
                from: candidate.start,
                to: candidate.end
            ),
            averagePowerWatts: timeline.averagePower(
                from: candidate.start,
                to: candidate.end
            ),
            sourcePointRange: range.sourcePointRange,
            displayPriority: displayPriority
        )
    }

    /// The stored subtitle is persisted with the workout, so it is formatted
    /// in a fixed locale; `SegmentHighlight.displaySubtitle` localizes it.
    private static func formatPace(_ paceSeconds: Double) -> String {
        DisplayFormatter.formatPace(paceSeconds, locale: storageLocale)
    }

    private static let storageLocale = Locale(identifier: "en_US_POSIX")
}
