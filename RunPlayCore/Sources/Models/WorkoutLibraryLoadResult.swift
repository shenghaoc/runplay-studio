import Foundation

/// Organisation snapshot returned with a successful library load.
public struct WorkoutLibraryOrganizationSnapshot: Sendable, Equatable {
    public var tags: [WorkoutTag]
    public var tagAssignments: [WorkoutTagAssignment]
    public var smartCollections: [WorkoutSmartCollection]
    public var routeGroups: [WorkoutRouteGroup]
    public var routeGroupAssignments: [WorkoutRouteGroupAssignment]

    public init(
        tags: [WorkoutTag] = [],
        tagAssignments: [WorkoutTagAssignment] = [],
        smartCollections: [WorkoutSmartCollection] = [],
        routeGroups: [WorkoutRouteGroup] = [],
        routeGroupAssignments: [WorkoutRouteGroupAssignment] = []
    ) {
        self.tags = tags
        self.tagAssignments = tagAssignments
        self.smartCollections = smartCollections
        self.routeGroups = routeGroups
        self.routeGroupAssignments = routeGroupAssignments
    }

    init(_ state: WorkoutLibraryState) {
        self.init(
            tags: state.tags,
            tagAssignments: state.tagAssignments,
            smartCollections: state.smartCollections,
            routeGroups: state.routeGroups,
            routeGroupAssignments: state.routeGroupAssignments
        )
    }

    public static let empty = WorkoutLibraryOrganizationSnapshot()

    public var tagIDsByWorkout: [UUID: Set<UUID>] {
        var map: [UUID: Set<UUID>] = [:]
        for assignment in tagAssignments {
            map[assignment.workoutID] = assignment.tagIDSet
        }
        return map
    }

    public var tagsByID: [UUID: WorkoutTag] {
        Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
    }

    public var isEmpty: Bool {
        tags.isEmpty && tagAssignments.isEmpty && smartCollections.isEmpty
            && routeGroups.isEmpty && routeGroupAssignments.isEmpty
    }
}

/// Result of reading the persisted workout library before UI state is applied.
public enum WorkoutLibraryLoadResult: Sendable {
    /// No persisted workouts. May still carry organisation from an empty
    /// library (`libraryExists`) so tags/collections survive.
    case demos(
        errorMessage: String?,
        organization: WorkoutLibraryOrganizationSnapshot = .empty,
        libraryExists: Bool = false
    )
    /// A library with at least one workout.
    case workouts(
        [WorkoutSummary],
        selectedWorkoutID: UUID?,
        favoriteWorkoutIDs: Set<UUID>,
        organization: WorkoutLibraryOrganizationSnapshot,
        warning: String?
    )
}
