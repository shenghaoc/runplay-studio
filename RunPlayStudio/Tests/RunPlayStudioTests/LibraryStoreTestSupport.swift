import Foundation
import SwiftData
import Testing
@testable import RunPlayCore

nonisolated extension SwiftDataWorkoutLibraryStore {
    /// Replace a run's data with bytes that are not a workout. The run stays
    /// listed.
    func damageData(of id: UUID) throws {
        let context = try makeContext()
        let payload = try #require(try context.fetch(Self.payload(of: id)).first)
        payload.data = Data("not a workout".utf8)
        try context.save()
    }

    /// Replace the personal records in a run's row with bytes that do not
    /// decode.
    func damageSummary(of id: UUID) throws {
        let context = try makeContext()
        let row = try #require(try context.fetch(FetchDescriptor<RunRecord>(predicate: #Predicate { $0.workoutID == id })).first)
        row.personalRecords = Data("{".utf8)
        try context.save()
    }

    /// Whether the store holds data for a run, listed or not.
    func hasData(for id: UUID) throws -> Bool {
        try makeContext().fetchCount(Self.payload(of: id)) > 0
    }

    private static func payload(of id: UUID) -> FetchDescriptor<RunPayload> {
        FetchDescriptor(predicate: #Predicate { $0.workoutID == id })
    }
}
