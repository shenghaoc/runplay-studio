import Foundation
import RunPlayCore

/// Full workouts for the views that need route points.
///
/// The application state holds only a `WorkoutSummary` per workout. A saved
/// workout is read from the library when a view opens it; one the library
/// does not hold (a bundled demo, or any workout in an application state
/// without a store) stays in memory. The runs opened last stay too, so going
/// back to one does not read it from the library again.
final class WorkoutDetailLoader {
    private let store: (any WorkoutLoading)?
    private var unsaved: [UUID: RunWorkout] = [:]
    /// Library workouts whose newest values could not be saved: a backfill or
    /// an elevation correction computed them and the save failed. They stand in
    /// for the older stored copy until a save succeeds or the library is read
    /// again. They are kept apart from `recent`, which holds only what the
    /// library holds.
    private var unwritten: [UUID: RunWorkout] = [:]
    /// Saved workouts as the library holds them.
    private var recent = RecentWorkoutCache<RunWorkout>()
    /// Changes announced per workout since launch. A read that overlaps one is
    /// repeated, so an edited workout is never replaced by its older stored copy.
    private var revisions: [UUID: Int] = [:]
    /// Counts the times the library was replaced. A read that began in an
    /// earlier library is not kept.
    private var libraryGeneration = 0
    /// The workouts on screen: the open one and its comparison. They stay in
    /// memory whatever was opened since.
    var displayedWorkoutIDs: @MainActor () -> Set<UUID> = { [] }

    init(store: (any WorkoutLoading)?) {
        self.store = store
    }

    /// Keeps workouts that the library does not hold.
    func keepUnsaved(_ workouts: [RunWorkout]) {
        for workout in workouts {
            unsaved[workout.id] = workout
        }
    }

    /// Call when the library was read again or replaces the demos.
    func forgetAll() {
        libraryGeneration += 1
        unsaved.removeAll()
        unwritten.removeAll()
        recent.removeAll()
    }

    /// Call when a workout was deleted. A read of it that is under way is
    /// repeated, and then fails, so the deleted route is not kept.
    func forget(_ id: UUID) {
        revisions[id, default: 0] += 1
        unsaved[id] = nil
        unwritten[id] = nil
        recent.remove(id)
    }

    /// Call when a workout was imported, or its contents changed.
    ///
    /// - Parameter isSaved: False when the change could not be saved in the
    ///   library. The workout is then kept in memory, so a view that
    ///   opens it gets the values the library shows, until a later change of
    ///   that workout is saved or the library is read again.
    func workoutDidChange(_ workout: RunWorkout, isSaved: Bool = true) {
        revisions[workout.id, default: 0] += 1
        if store == nil || unsaved[workout.id] != nil {
            unsaved[workout.id] = workout
        } else if isSaved {
            unwritten[workout.id] = nil
            if recent.contains(workout.id) {
                keepRecent(workout)
            }
        } else {
            // The library's copy is older than this value.
            unwritten[workout.id] = workout
            recent.remove(workout.id)
        }
    }

    /// Whether the workout in memory is newer than the library's copy.
    func hasUnwrittenChanges(id: UUID) -> Bool {
        unwritten[id] != nil
    }

    /// The workout when it is in memory already. This counts as a use of a
    /// recent run.
    func workoutInMemory(id: UUID) -> RunWorkout? {
        unsaved[id] ?? unwritten[id] ?? recent.value(for: id)
    }

    /// The workout for a view that opens it, which makes it a recent one.
    func workout(id: UUID) async throws -> RunWorkout {
        if let workout = workoutInMemory(id: id) { return workout }
        let generation = libraryGeneration
        let workout = try await workoutForOneUse(id: id)
        // The read was repeated until no change or deletion of this workout
        // overlapped it. A replaced library is the one case left.
        if generation == libraryGeneration, unsaved[id] == nil, unwritten[id] == nil {
            keepRecent(workout)
        }
        return workout
    }

    /// The workout for a task that reads its route once, such as one of many
    /// members of a route group. The recent runs, and the order in which they
    /// leave, stay as they are.
    func workoutForOneUse(id: UUID) async throws -> RunWorkout {
        while true {
            if let workout = unsaved[id] ?? unwritten[id] ?? recent.peek(for: id) { return workout }
            guard let store else { throw WorkoutLibraryError.workoutMissing(id) }
            let revision = revisions[id]
            let workout = try await store.loadWorkout(id: id)
            if revisions[id] == revision { return workout }
        }
    }

    /// The workouts with these IDs, in the order of `ids`.
    func workouts(ids: [UUID]) async throws -> [RunWorkout] {
        var found = unsaved.merging(unwritten) { kept, _ in kept }
        if let store {
            for workout in try await store.loadWorkouts(ids: ids.filter { found[$0] == nil }) {
                found[workout.id] = workout
            }
        }
        return try ids.map {
            guard let workout = found[$0] else { throw WorkoutLibraryError.workoutMissing($0) }
            return workout
        }
    }

    private func keepRecent(_ workout: RunWorkout) {
        recent.insert(workout, for: workout.id, pointCount: workout.pointCount, displayed: displayedWorkoutIDs())
    }
}
