import Foundation

/// A library workout without its recorded samples.
///
/// The library keeps one per workout: the sidebar, All Runs, Trends, Personal
/// Records and the duplicate checks of an import read nothing else. It has no
/// route points and no heart-rate series, so code that needs them has to load
/// the `RunWorkout`; it cannot mistake a summary for a run without a route.
///
/// Built from a decoded workout and never persisted.
public struct WorkoutSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let metadata: WorkoutMetadata
    public let source: WorkoutSource
    public let summary: RunSummary
    public let personalRecords: WorkoutPersonalRecords?
    public let trainingLoad: TrainingLoadSnapshot?
    public let analysisVersion: Int
    public let normalizationVersion: Int
    public let importProvenance: WorkoutImportProvenance?
    public let demElevationCorrection: DEMElevationCorrection?
    public let hasRecordedLaps: Bool

    /// Number of points in the workout's route; 0 for a workout without one.
    public let pointCount: Int
    /// The route's first and last point IDs. With `pointCount` and
    /// `normalizationVersion` they tell whether a route changed.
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
        trainingLoad = workout.trainingLoad
        analysisVersion = workout.analysisVersion
        normalizationVersion = workout.normalizationVersion
        importProvenance = workout.importProvenance
        demElevationCorrection = workout.demElevationCorrection
        hasRecordedLaps = !workout.recordedLaps.isEmpty
        pointCount = workout.routePoints.count
        firstPointID = workout.routePoints.first?.id
        lastPointID = workout.routePoints.last?.id
        firstPointTimestamp = workout.routePoints.first?.timestamp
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
