import Foundation

/// The library operation in progress.
public enum LibraryOperationState: Equatable {
    case idle
    case loadingLibrary
    case importing(filename: String)
    case deleting(workoutID: UUID)
    /// Reading an archive, or a FIT file that can hold several runs.
    case scanning(filename: String)
    /// Importing several runs. The import screen shows the progress.
    case importingBatch
}

/// Top-level workspace mode. Mutually exclusive destinations.
enum AppWorkspaceMode: Hashable, Sendable {
    case workout
    case comparison
    case personalHeatmap
    case trends
    case personalRecords
    case routeGroups
    case workoutLibrary
}

/// Menu-level command routed through the same workspace transition methods as
/// sidebar selection. Kept separate from the visible workspace state.
enum AppWorkspaceCommand {
    case showPersonalHeatmap
    case showTrends
    case showPersonalRecords
    case showRouteGroups
    case showAllRuns
}

/// A cumulative-distance range to emphasize on the workout map and charts.
struct HighlightedWorkoutRange: Equatable, Sendable {
    let workoutID: UUID
    let startDistanceMeters: Double
    let endDistanceMeters: Double
}
