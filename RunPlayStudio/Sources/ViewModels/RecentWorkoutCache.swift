import Foundation

/// Values that grow with a workout's route, kept for the workouts used last.
///
/// A route can have up to a million points, so the number of points is bounded
/// along with the number of workouts. The bounds do not apply to the workouts
/// that an insertion names as displayed, or to the one it inserts: the open
/// workout and its comparison stay, however long their routes and however
/// long ago they were used.
struct RecentWorkoutCache<Value> {
    private struct Entry {
        let workoutID: UUID
        let value: Value
        let pointCount: Int
    }

    private let maximumCount: Int
    private let maximumPointCount: Int
    /// The entry used last is at the end.
    private var entries: [Entry] = []

    init(maximumCount: Int = 6, maximumPointCount: Int = 200_000) {
        self.maximumCount = maximumCount
        self.maximumPointCount = maximumPointCount
    }

    /// Does not count as a use.
    func contains(_ workoutID: UUID) -> Bool {
        entries.contains { $0.workoutID == workoutID }
    }

    /// The value, which does not count as a use: the order in which entries
    /// leave stays as it is.
    func peek(for workoutID: UUID) -> Value? {
        entries.last { $0.workoutID == workoutID }?.value
    }

    /// The value, which counts as a use.
    mutating func value(for workoutID: UUID) -> Value? {
        guard let index = entries.lastIndex(where: { $0.workoutID == workoutID }) else { return nil }
        let entry = entries[index]
        if index != entries.count - 1 {
            entries.remove(at: index)
            entries.append(entry)
        }
        return entry.value
    }

    /// - Parameter displayed: The workouts on screen. Their entries stay.
    mutating func insert(_ value: Value, for workoutID: UUID, pointCount: Int, displayed: Set<UUID> = []) {
        remove(workoutID)
        entries.append(Entry(workoutID: workoutID, value: value, pointCount: pointCount))
        var points = entries.reduce(0) { $0 + $1.pointCount }
        // The oldest entry that may leave goes first.
        var index = 0
        while index < entries.count - 1, entries.count > maximumCount || points > maximumPointCount {
            if displayed.contains(entries[index].workoutID) {
                index += 1
            } else {
                points -= entries.remove(at: index).pointCount
            }
        }
    }

    mutating func remove(_ workoutID: UUID) {
        entries.removeAll { $0.workoutID == workoutID }
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
