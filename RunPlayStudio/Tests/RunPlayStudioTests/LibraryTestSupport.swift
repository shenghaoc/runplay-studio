import RunPlayCore
@testable import RunPlayStudio

extension [RunWorkout] {
    /// What the application keeps of these workouts.
    var summaries: [WorkoutSummary] { map(WorkoutSummary.init) }
}

extension AppState {
    /// Show workouts that only the test holds; opening one finds it in memory.
    func showLibrary(_ workouts: [RunWorkout]) {
        workoutDetails.keepUnsaved(workouts)
        self.workouts = workouts.summaries
    }
}
