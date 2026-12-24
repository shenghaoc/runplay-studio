import Foundation
import SwiftData
import Testing
@testable import RunPlayCore

extension SwiftDataWorkoutLibraryStore {
    /// The saved state. Fails the test when nothing has been saved.
    func savedState(sourceLocation: SourceLocation = #_sourceLocation) throws -> WorkoutLibraryState {
        try #require(try loadState(), sourceLocation: sourceLocation)
    }

    /// Whether the store holds data for a run, listed or not.
    func hasData(for id: UUID) -> Bool {
        ((try? payloadCount(for: id)) ?? 0) > 0
    }

    func payloadCount(for id: UUID? = nil) throws -> Int {
        let context = try makeContext()
        guard let id else { return try context.fetchCount(FetchDescriptor<RunPayload>()) }
        return try context.fetchCount(FetchDescriptor<RunPayload>(predicate: #Predicate { $0.workoutID == id }))
    }

    /// Replace a run's data with bytes that are not a workout.
    func damageData(of id: UUID, with data: Data = Data("not a workout".utf8)) throws {
        try editPayload(of: id) { $0.data = data }
    }

    /// Delete a run's data and leave its row.
    func removeData(of id: UUID) throws {
        let context = try makeContext()
        try context.delete(model: RunPayload.self, where: #Predicate { $0.workoutID == id })
        try context.save()
    }

    /// Change a run's encoded data as a JSON object.
    func editJSON(of id: UUID, _ edit: (inout [String: Any]) throws -> Void) throws {
        try editPayload(of: id) { payload in
            var json = try #require(JSONSerialization.jsonObject(with: payload.data) as? [String: Any])
            try edit(&json)
            payload.data = try JSONSerialization.data(withJSONObject: json)
        }
    }

    private func editPayload(of id: UUID, _ edit: (RunPayload) throws -> Void) throws {
        let context = try makeContext()
        let payload = try #require(try context.fetch(FetchDescriptor<RunPayload>(predicate: #Predicate { $0.workoutID == id })).first)
        try edit(payload)
        try context.save()
    }
}
