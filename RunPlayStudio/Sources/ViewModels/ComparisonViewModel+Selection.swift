import Foundation
import RunPlayCore

/// Choosing, entering and leaving the comparison workspace.
extension ComparisonViewModel {
    /// Set the comparison workout and enter comparison mode.
    func setComparison(_ workout: RunWorkout?) {
        guard let host else { return }
        cancelOpening()
        let wasComparing = host.isComparisonWorkspaceActive
        comparisonSelectionMessage = nil
        guard let workout else {
            clearComparison()
            return
        }
        guard host.selectedWorkout != nil else {
            comparisonWorkout = nil
            host.showComparisonWorkspace(false)
            comparisonSelectionMessage = studioLocalized("Select a primary run first.")
            return
        }
        guard canCompare(workout.id) else {
            comparisonWorkout = nil
            host.showComparisonWorkspace(false)
            comparisonSelectionMessage = studioLocalized("Choose a different run to compare.")
            return
        }
        // SwiftUI pickers may write their already-selected value while
        // reconciling a restored view. Treat that as a no-op so a valid
        // restored Route-Aware position is not cleared and recomputed.
        if host.isComparisonWorkspaceActive, comparisonWorkout?.id == workout.id {
            return
        }

        host.cancelActiveWorkspaceWork()
        comparisonWorkout = workout
        host.showComparisonWorkspace(true)
        clampComparisonDistance()
        notifyPairChanged()
        host.requestSessionSave(replay: false)
        if !wasComparing {
            announcementPolicy.handle(.comparisonEntered)
        }
    }

    /// Clear comparison mode and return to the selected workout.
    func clearComparison() {
        let wasComparing = host?.isComparisonWorkspaceActive ?? false
        resetPair()
        if wasComparing {
            host?.showComparisonWorkspace(false)
        }
        host?.requestSessionSave(replay: false)
        if wasComparing {
            announcementPolicy.handle(.comparisonExited)
        }
    }

    /// Enter comparison mode without a specific comparison workout,
    /// showing the empty state so users can import additional runs.
    func enterEmptyComparisonMode() {
        guard let host else { return }
        let wasComparing = host.isComparisonWorkspaceActive
        host.cancelActiveWorkspaceWork()
        comparisonWorkout = nil
        comparisonSelectionMessage = nil
        host.showComparisonWorkspace(true)
        host.requestSessionSave(replay: false)
        if !wasComparing {
            announcementPolicy.handle(.comparisonEntered)
        }
    }

    /// Whether the supplied workout can be compared with the current primary selection.
    func canCompare(_ workoutID: UUID) -> Bool {
        guard let selectedWorkout = host?.selectedWorkout else { return false }
        return selectedWorkout.id != workoutID
    }

    /// Other workouts available for comparison (excluding current selection).
    var availableForComparison: [WorkoutSummary] {
        guard let host else { return [] }
        guard let selected = host.selectedWorkout else { return host.workouts }
        return host.workouts.filter { $0.id != selected.id }
    }
}
