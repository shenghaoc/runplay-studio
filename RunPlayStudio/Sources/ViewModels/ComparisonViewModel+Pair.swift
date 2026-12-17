import Foundation
import RunPlayCore

/// What the comparison workspace needs from the application state.
@MainActor
protocol ComparisonWorkspaceHost: AnyObject {
    /// The primary workout of the pair.
    var selectedWorkout: RunWorkout? { get }
    var workouts: [WorkoutSummary] { get }
    var isComparisonWorkspaceActive: Bool { get }
    /// Cancel the background work of the workspace being left.
    func cancelActiveWorkspaceWork()
    /// Show the comparison workspace, or the selected workout.
    func showComparisonWorkspace(_ shown: Bool)
    /// The workout when it is in memory already.
    func workoutInMemory(id: UUID) -> RunWorkout?
    /// The workout with its route; a failure is reported.
    func loadWorkout(id: UUID) async -> RunWorkout?
    func analysisContext(for workout: RunWorkout) -> WorkoutAnalysisContext
    func requestSessionSave(replay: Bool)
}

/// The compared pair and the values derived from it.
extension ComparisonViewModel {
    /// Forget the compared workout, its message, distance and alignment.
    func resetPair() {
        cancelOpening()
        comparisonWorkout = nil
        comparisonSelectionMessage = nil
        selectedComparisonDistanceMeters = 0
        clear()
    }

    /// Switch comparison alignment mode (Distance vs Route-Aware).
    func setComparisonAlignmentMode(_ mode: ComparisonAlignmentMode) {
        let pair = comparisonPair
        setAlignmentMode(
            mode,
            pair: pair,
            primaryContext: pair.map { context(for: $0.primary) },
            comparisonContext: pair.map { context(for: $0.comparison) }
        )
        host?.requestSessionSave(replay: false)
    }

    /// Start the alignment work for a newly chosen pair.
    func notifyPairChanged() {
        guard let pair = comparisonPair else { return }
        pairDidChange(
            pair: pair,
            primaryContext: context(for: pair.primary),
            comparisonContext: context(for: pair.comparison)
        )
    }

    /// Restores the persisted peer, distance, alignment mode and aligned
    /// progress. Route-Aware alignment is recomputed from the current
    /// workout data.
    func restorePair(with peer: RunWorkout, from comparison: AppSessionComparisonState?) {
        comparisonWorkout = peer
        comparisonSelectionMessage = nil
        selectedComparisonDistanceMeters = comparison?.distanceMeters ?? 0
        let restoredMode = ComparisonAlignmentMode(
            rawValue: comparison?.alignmentModeRaw ?? ComparisonAlignmentMode.distance.rawValue
        ) ?? .distance
        restoreAlignmentMode(restoredMode)
        let restoredAlignedProgress = comparison?.alignedProgressMeters ?? 0
        clampComparisonDistance()
        // Recompute Route-Aware from current workout data; do not trust
        // persisted alignment anchors.
        if restoredMode == .routeAware, let pair = comparisonPair {
            ensureRouteAlignment(
                pair: pair,
                primaryContext: context(for: pair.primary),
                comparisonContext: context(for: pair.comparison)
            )
        }
        // `ensureRouteAlignment` may publish a cached result
        // synchronously. Restore the scalar selection afterwards, then
        // clamp now for a cache hit or when the async result publishes.
        selectedAlignedProgressMeters = restoredAlignedProgress
        if routeAlignmentLoadState == .ready {
            clampAlignedProgress()
        }
    }

    /// The comparison state to persist, for a peer that is not the primary.
    func sessionState() -> AppSessionComparisonState? {
        guard let peer = comparisonWorkout,
              let primary = host?.selectedWorkout,
              primary.id != peer.id else {
            return nil
        }
        return AppSessionComparisonState(
            peerWorkoutID: peer.id,
            distanceMeters: clampedComparisonDistanceMeters,
            alignmentModeRaw: alignmentMode.rawValue,
            alignedProgressMeters: persistableAlignedProgressMeters
        )
    }

    /// Get the current comparison pair, if both workouts are selected.
    var comparisonPair: ComparisonPair? {
        guard let primary = host?.selectedWorkout,
              let comparison = comparisonWorkout,
              primary.id != comparison.id else {
            return nil
        }
        return ComparisonPair(primary: primary, comparison: comparison)
    }

    /// Get the comparison summary, if available.
    var comparisonSummary: WorkoutComparisonSummary? {
        guard let pair = comparisonPair else { return nil }
        return comparisonService.compare(
            primary: pair.primary,
            comparison: pair.comparison,
            primaryContext: context(for: pair.primary),
            comparisonContext: context(for: pair.comparison)
        )
    }

    /// Get calculated split comparisons, if available.
    var splitComparisons: [SplitComparison] {
        guard let pair = comparisonPair else { return [] }
        return comparisonService.compareSplits(primary: pair.primary, comparison: pair.comparison)
    }

    /// Ordinal recorded-lap comparisons when either workout has source laps.
    var recordedLapComparisons: [RecordedLapComparison] {
        guard let pair = comparisonPair else { return [] }
        return comparisonService.compareRecordedLaps(
            primary: pair.primary,
            comparison: pair.comparison
        )
    }

    /// Get pace comparison metrics over distance.
    var comparisonMetrics: [ComparisonMetricPoint] {
        guard let pair = comparisonPair else { return [] }
        return comparisonService.compareMetricsOverDistance(
            primary: pair.primary,
            comparison: pair.comparison,
            primaryContext: context(for: pair.primary),
            comparisonContext: context(for: pair.comparison)
        )
    }

    /// Common distance for both routes (clamped).
    var comparisonCommonDistanceMeters: Double {
        guard let pair = comparisonPair else { return 0 }
        return min(
            context(for: pair.primary).timeline.totalDistanceMeters,
            context(for: pair.comparison).timeline.totalDistanceMeters
        )
    }

    /// Selected comparison distance constrained to the current route pair.
    var clampedComparisonDistanceMeters: Double {
        max(0, min(selectedComparisonDistanceMeters, comparisonCommonDistanceMeters))
    }

    /// Metrics at the selected comparison distance.
    var comparisonDistanceMetrics: ComparisonDistanceMetrics {
        guard let pair = comparisonPair else {
            return ComparisonDistanceMetrics(
                selectedDistanceMeters: 0,
                primaryElapsedSeconds: nil, comparisonElapsedSeconds: nil,
                timeDeltaSeconds: nil,
                primaryPaceSecondsPerKm: nil, comparisonPaceSecondsPerKm: nil,
                paceDeltaSecondsPerKm: nil,
                primaryScenePoint: nil, comparisonScenePoint: nil
            )
        }
        return comparisonService.metricsAtDistance(
            clampedComparisonDistanceMeters,
            primary: pair.primary,
            comparison: pair.comparison,
            primaryContext: context(for: pair.primary),
            comparisonContext: context(for: pair.comparison)
        )
    }

    /// Route-Aware matched-section metrics at the selected aligned progress.
    var comparisonAlignedMetrics: ComparisonAlignedMetrics {
        guard let pair = comparisonPair else { return .empty }
        return alignedMetrics(
            primary: pair.primary,
            comparison: pair.comparison,
            primaryContext: context(for: pair.primary),
            comparisonContext: context(for: pair.comparison)
        )
    }

    /// Clamp the selected comparison distance to the common route distance.
    func clampComparisonDistance() {
        let common = comparisonCommonDistanceMeters
        if selectedComparisonDistanceMeters > common {
            selectedComparisonDistanceMeters = common
        }
        if selectedComparisonDistanceMeters < 0 {
            selectedComparisonDistanceMeters = 0
        }
        host?.requestSessionSave(replay: false)
    }

    /// Comparison warnings filtered for the active alignment mode.
    var comparisonDisplayWarnings: [ComparisonWarning] {
        guard let warnings = comparisonSummary?.warnings else { return [] }
        if isRouteAwareReady {
            return warnings.filter { $0 != .differentRouteShape }
        }
        return warnings
    }

    /// The host's cached analysis context. A pair exists only while the
    /// host does, so the fallback builds an uncached context.
    private func context(for workout: RunWorkout) -> WorkoutAnalysisContext {
        host?.analysisContext(for: workout) ?? WorkoutAnalysisContext(workout: workout)
    }
}
