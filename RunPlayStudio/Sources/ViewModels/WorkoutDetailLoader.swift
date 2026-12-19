import Foundation
import RunPlayCore

/// Full workouts for the views that need route points.
///
/// The application state holds only a `WorkoutSummary` per workout. A saved
/// workout is read from the library when a view opens it; one the library
/// does not hold (a bundled demo, or any workout in an application state
/// without a store) stays in memory.
@MainActor
final class WorkoutDetailLoader {
    private let store: (any WorkoutLoading)?
    private var unsaved: [UUID: RunWorkout] = [:]
    /// Library workouts whose newest values could not be written to their
    /// files: a backfill or an elevation correction computed them and the
    /// save failed. They stand in for the older file until a save succeeds.
    private var unwritten: [UUID: RunWorkout] = [:]
    /// Changes announced per workout since launch. A read that overlaps one is
    /// repeated, so an edited workout is never replaced by its older file.
    private var revisions: [UUID: Int] = [:]

    init(store: (any WorkoutLoading)?) {
        self.store = store
    }

    /// Keeps workouts that the library does not hold.
    func keepUnsaved(_ workouts: [RunWorkout]) {
        for workout in workouts {
            unsaved[workout.id] = workout
        }
    }

    /// Forgets every workout kept in memory: the library was replaced.
    func forgetUnsaved() {
        unsaved.removeAll()
        unwritten.removeAll()
    }

    /// Forgets a deleted workout.
    func forget(_ id: UUID) {
        revisions[id, default: 0] += 1
        unsaved[id] = nil
        unwritten[id] = nil
    }

    /// Call when a workout was imported, or its contents changed.
    ///
    /// - Parameter isSaved: False when the change could not be written to the
    ///   workout's file. The workout is then kept in memory, so a view that
    ///   opens it gets the values the library shows, until a later change of
    ///   that workout is saved.
    func workoutDidChange(_ workout: RunWorkout, isSaved: Bool = true) {
        revisions[workout.id, default: 0] += 1
        if store == nil || unsaved[workout.id] != nil {
            unsaved[workout.id] = workout
        } else {
            unwritten[workout.id] = isSaved ? nil : workout
        }
    }

    /// Whether the workout in memory is newer than its file.
    func hasUnwrittenChanges(id: UUID) -> Bool {
        unwritten[id] != nil
    }

    /// The workout when it is in memory already.
    func workoutInMemory(id: UUID) -> RunWorkout? {
        unsaved[id] ?? unwritten[id]
    }

    func workout(id: UUID) async throws -> RunWorkout {
        while true {
            if let workout = workoutInMemory(id: id) { return workout }
            guard let store else { throw WorkoutLibraryError.workoutFileMissing(id) }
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
            guard let workout = found[$0] else { throw WorkoutLibraryError.workoutFileMissing($0) }
            return workout
        }
    }
}
