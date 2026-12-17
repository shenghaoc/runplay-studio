import Foundation
@testable import RunPlayCore

extension [RunWorkout] {
    /// What the application keeps of these workouts.
    var summaries: [WorkoutSummary] { map(WorkoutSummary.init) }
}
