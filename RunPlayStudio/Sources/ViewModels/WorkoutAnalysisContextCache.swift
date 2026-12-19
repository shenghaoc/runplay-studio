import Foundation
import RunPlayCore

/// Main-actor-owned immutable analysis contexts of the workouts used last.
///
/// Avoids rebuilding 100k-point elevation profiles from multiple SwiftUI
/// computed properties. An entry is valid only while the workout's route and
/// DEM correction are unchanged.
@MainActor
final class WorkoutAnalysisContextCache {
    private struct Entry {
        let normalizationVersion: Int
        let pointCount: Int
        let firstPointID: UUID?
        let lastPointID: UUID?
        /// DEM correction changes elevation without changing any point ID.
        let demElevationCorrection: DEMElevationCorrection?
        let context: WorkoutAnalysisContext
    }

    private var entries = RecentWorkoutCache<Entry>()
    /// The workouts on screen: their contexts stay.
    var displayedWorkoutIDs: @MainActor () -> Set<UUID> = { [] }

    func context(for workout: RunWorkout) -> WorkoutAnalysisContext {
        if let cached = cachedContext(for: workout) {
            return cached
        }
        let context = WorkoutAnalysisContext(workout: workout)
        let entry = Entry(
            normalizationVersion: workout.normalizationVersion,
            pointCount: workout.routePoints.count,
            firstPointID: workout.routePoints.first?.id,
            lastPointID: workout.routePoints.last?.id,
            demElevationCorrection: workout.demElevationCorrection,
            context: context
        )
        entries.insert(
            entry, for: workout.id, pointCount: workout.pointCount, displayed: displayedWorkoutIDs()
        )
        return context
    }

    /// Return an already-derived context without performing route-sized work.
    /// Callers that can derive off-main use this to reuse a valid cache entry
    /// while avoiding a synchronous cache miss on the main actor.
    func cachedContext(for workout: RunWorkout) -> WorkoutAnalysisContext? {
        if let cached = entries.value(for: workout.id),
           cached.normalizationVersion == workout.normalizationVersion,
           cached.pointCount == workout.routePoints.count,
           cached.firstPointID == workout.routePoints.first?.id,
           cached.lastPointID == workout.routePoints.last?.id,
           cached.demElevationCorrection == workout.demElevationCorrection {
            return cached.context
        }
        return nil
    }

    func remove(_ workoutID: UUID) {
        entries.remove(workoutID)
    }

    func removeAll() {
        entries.removeAll()
    }
}
