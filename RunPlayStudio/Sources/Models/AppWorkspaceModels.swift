import Foundation

/// Observable state for library operations.
public enum LibraryOperationState: Equatable {
    case idle
    case loadingLibrary
    case importing(filename: String)
    case deleting(workoutID: UUID)
    case scanningArchive(filename: String)
    case importingArchive
    case scanningFITFile(filename: String)
    case importingFITSessions
}

/// How far the background upgrade of outdated runs has come.
struct LibraryUpgradeProgress: Equatable {
    var completed: Int
    var total: Int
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
