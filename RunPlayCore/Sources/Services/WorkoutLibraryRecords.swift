import Foundation
import SwiftData

// The library's rows. They stay inside `SwiftDataWorkoutLibraryStore`: every
// value that leaves the store is a struct. Rows refer to each other by UUID
// and not by relationship, because fetching a model also queries its to-many
// relationships.

/// The library itself: one row, inserted by the first save. A store without
/// it holds no library yet.
@Model
final class LibraryRecord {
    static let onlyKey = 0

    @Attribute(.unique) var key: Int = LibraryRecord.onlyKey
    var selectedWorkoutID: UUID?

    init() {}
}

/// One listed run: its `WorkoutSummary`, its place in the library and its
/// favourite marker. The route is in `RunPayload`.
@Model
final class RunRecord {
    @Attribute(.unique) var workoutID: UUID
    /// Sort key of the library order. Positions rise but may have gaps.
    var position: Int
    var isFavorite: Bool = false
    /// `WorkoutSummary` as JSON.
    var summaryData: Data

    init(_ summary: WorkoutSummary, position: Int) throws {
        workoutID = summary.id
        self.position = position
        summaryData = try JSONEncoder().encode(summary)
    }

    /// `nil` when the stored summary cannot be decoded or is of another run.
    func summary(decoder: JSONDecoder) -> WorkoutSummary? {
        guard let summary = try? decoder.decode(WorkoutSummary.self, from: summaryData),
              summary.id == workoutID else { return nil }
        return summary
    }

    func setSummary(_ summary: WorkoutSummary) throws {
        summaryData = try JSONEncoder().encode(summary)
    }
}

/// A complete run, encoded. Without a `RunRecord` of the same ID it belongs
/// to a batch import that did not commit, and the library does not list it.
@Model
final class RunPayload {
    @Attribute(.unique) var workoutID: UUID
    /// `RunWorkout` as JSON.
    @Attribute(.externalStorage) var data: Data

    init(workoutID: UUID, data: Data) {
        self.workoutID = workoutID
        self.data = data
    }
}

@Model
final class TagRecord {
    @Attribute(.unique) var tagID: UUID
    var position: Int
    var name: String
    var color: String

    init(_ tag: WorkoutTag, position: Int) {
        tagID = tag.id
        self.position = position
        name = tag.name
        color = tag.color.rawValue
    }

    var value: WorkoutTag {
        WorkoutTag(id: tagID, name: name, color: WorkoutTagColor(rawValue: color) ?? .default)
    }

    func setValue(_ tag: WorkoutTag) {
        name = tag.name
        color = tag.color.rawValue
    }
}

/// One tag on one run.
@Model
final class TagAssignmentRecord {
    #Unique<TagAssignmentRecord>([\.workoutID, \.tagID])

    struct Key: Hashable {
        let workoutID: UUID
        let tagID: UUID
    }

    var workoutID: UUID
    var tagID: UUID

    init(workoutID: UUID, tagID: UUID) {
        self.workoutID = workoutID
        self.tagID = tagID
    }

    var key: Key { Key(workoutID: workoutID, tagID: tagID) }
}

@Model
final class SmartCollectionRecord {
    @Attribute(.unique) var collectionID: UUID
    var position: Int
    var name: String
    /// `WorkoutLibrarySavedQuery` as JSON.
    var query: Data

    init(_ collection: WorkoutSmartCollection, position: Int) throws {
        collectionID = collection.id
        self.position = position
        name = collection.name
        query = try JSONEncoder().encode(collection.query)
    }

    func value() throws -> WorkoutSmartCollection {
        WorkoutSmartCollection(
            id: collectionID,
            name: name,
            query: try JSONDecoder().decode(WorkoutLibrarySavedQuery.self, from: query)
        )
    }

    func setValue(_ collection: WorkoutSmartCollection) throws {
        name = collection.name
        query = try JSONEncoder().encode(collection.query)
    }
}

@Model
final class RouteGroupRecord {
    @Attribute(.unique) var groupID: UUID
    var name: String?
    var derivedName: String?
    /// `WorkoutRouteGroupSummary` as JSON.
    var representativeSummary: Data?

    init(_ group: WorkoutRouteGroup) throws {
        groupID = group.id
        try setValue(group)
    }

    func value() throws -> WorkoutRouteGroup {
        WorkoutRouteGroup(
            id: groupID,
            name: name,
            representativeSummary: try representativeSummary.map {
                try JSONDecoder().decode(WorkoutRouteGroupSummary.self, from: $0)
            },
            derivedName: derivedName
        )
    }

    func setValue(_ group: WorkoutRouteGroup) throws {
        name = group.name
        derivedName = group.derivedName
        representativeSummary = try group.representativeSummary.map { try JSONEncoder().encode($0) }
    }
}

/// The route group of one run. A run without a row has not been matched yet;
/// a row without a group is a run that belongs to none.
@Model
final class RouteGroupAssignmentRecord {
    @Attribute(.unique) var workoutID: UUID
    var groupID: UUID?
    var removedByUser: Bool

    init(_ assignment: WorkoutRouteGroupAssignment) {
        workoutID = assignment.workoutID
        groupID = assignment.groupID
        removedByUser = assignment.removedByUser
    }

    var value: WorkoutRouteGroupAssignment {
        WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: groupID, removedByUser: removedByUser)
    }

    func setValue(_ assignment: WorkoutRouteGroupAssignment) {
        groupID = assignment.groupID
        removedByUser = assignment.removedByUser
    }
}
