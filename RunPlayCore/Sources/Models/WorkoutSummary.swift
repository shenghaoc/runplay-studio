import Foundation

/// A library workout without its recorded samples.
///
/// The library keeps one per workout: the sidebar, All Runs, Trends, Personal
/// Records and the duplicate checks of an import read nothing else. It has no
/// route points and no heart-rate series, so code that needs them has to load
/// the `RunWorkout`; it cannot mistake a summary for a run without a route.
///
/// Built from a workout. The library store keeps its values in the run's row.
public struct WorkoutSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let metadata: WorkoutMetadata
    public let source: WorkoutSource
    public let summary: RunSummary
    public let personalRecords: WorkoutPersonalRecords?
    public let importProvenance: WorkoutImportProvenance?
    public let demElevationCorrection: DEMElevationCorrection?
    public let hasRecordedLaps: Bool

    /// Number of points in the workout's route; 0 for a workout without one.
    public let pointCount: Int
    /// The route's first and last point IDs. With `pointCount` they tell
    /// whether a route changed.
    public let firstPointID: UUID?
    public let lastPointID: UUID?
    /// Timestamp of the first route point: the start date of a workout that
    /// was recorded without one.
    public let firstPointTimestamp: Date?

    public init(_ workout: RunWorkout) {
        id = workout.id
        metadata = workout.metadata
        source = workout.source
        summary = workout.summary
        personalRecords = workout.personalRecords
        importProvenance = workout.importProvenance
        demElevationCorrection = workout.demElevationCorrection
        hasRecordedLaps = !workout.recordedLaps.isEmpty
        pointCount = workout.routePoints.count
        firstPointID = workout.routePoints.first?.id
        lastPointID = workout.routePoints.last?.id
        firstPointTimestamp = workout.routePoints.first?.timestamp
    }

    /// The summary the library store keeps for a workout.
    init(
        id: UUID,
        metadata: WorkoutMetadata,
        source: WorkoutSource,
        summary: RunSummary,
        personalRecords: WorkoutPersonalRecords?,
        importProvenance: WorkoutImportProvenance?,
        demElevationCorrection: DEMElevationCorrection?,
        hasRecordedLaps: Bool,
        pointCount: Int,
        firstPointID: UUID?,
        lastPointID: UUID?,
        firstPointTimestamp: Date?
    ) {
        self.id = id
        self.metadata = metadata
        self.source = source
        self.summary = summary
        self.personalRecords = personalRecords
        self.importProvenance = importProvenance
        self.demElevationCorrection = demElevationCorrection
        self.hasRecordedLaps = hasRecordedLaps
        self.pointCount = pointCount
        self.firstPointID = firstPointID
        self.lastPointID = lastPointID
        self.firstPointTimestamp = firstPointTimestamp
    }

    /// `RunWorkout.displayName` of the summarized workout.
    public var displayName: String {
        RunWorkout.displayName(for: metadata)
    }

    /// `RunWorkout.hasCorrectedElevationTotals` of the summarized workout.
    public var hasCorrectedElevationTotals: Bool {
        RunWorkout.hasCorrectedElevationTotals(summary: summary, correction: demElevationCorrection)
    }
}
