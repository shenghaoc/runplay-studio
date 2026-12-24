import Foundation

/// What the library knows about its runs besides the runs themselves.
///
/// It tracks ordered workout IDs, selection, favourites, user-defined tags
/// and smart collections, plus automatic route groups and their assignment
/// records. Membership lives in the assignment records; a workout with no
/// record has not been assigned yet.
///
/// `SwiftDataWorkoutLibraryStore` reads it from rows and writes back only the
/// rows that changed.
public struct WorkoutLibraryState: Equatable, Sendable {

    /// Ordered workout IDs (defines library / sidebar display order).
    public var workoutIDs: [UUID]

    /// Last-selected workout ID, if any.
    public var selectedWorkoutID: UUID?

    /// Local favourite markers. Only IDs present in `workoutIDs` are meaningful.
    public var favoriteWorkoutIDs: Set<UUID>

    /// Ordered user-defined tag definitions.
    public var tags: [WorkoutTag]

    /// Tag assignments (one record per tagged workout; empty omitted).
    public var tagAssignments: [WorkoutTagAssignment]

    /// Ordered smart collections (saved dynamic queries).
    public var smartCollections: [WorkoutSmartCollection]

    /// Automatic route groups, in ID order once saved. Membership is derived
    /// from `routeGroupAssignments`, so a group never stores a member list.
    public var routeGroups: [WorkoutRouteGroup]

    /// Route-group assignment records, one per evaluated workout. A record with
    /// a `nil` group ID means evaluated but ungrouped. The absence of a record
    /// means assignment has not run for that workout yet, so a later pass picks
    /// it up.
    public var routeGroupAssignments: [WorkoutRouteGroupAssignment]

    public init(
        workoutIDs: [UUID] = [],
        selectedWorkoutID: UUID? = nil,
        favoriteWorkoutIDs: Set<UUID> = [],
        tags: [WorkoutTag] = [],
        tagAssignments: [WorkoutTagAssignment] = [],
        smartCollections: [WorkoutSmartCollection] = [],
        routeGroups: [WorkoutRouteGroup] = [],
        routeGroupAssignments: [WorkoutRouteGroupAssignment] = []
    ) {
        self.workoutIDs = workoutIDs
        self.selectedWorkoutID = selectedWorkoutID
        self.favoriteWorkoutIDs = favoriteWorkoutIDs
        self.tags = tags
        self.tagAssignments = tagAssignments
        self.smartCollections = smartCollections
        self.routeGroups = routeGroups
        self.routeGroupAssignments = routeGroupAssignments
    }

    // MARK: - Organisation helpers

    public func tagIDs(forWorkoutID workoutID: UUID) -> Set<UUID> {
        tagAssignments.first { $0.workoutID == workoutID }?.tagIDSet ?? []
    }

    public mutating func setTagIDs(_ tagIDs: Set<UUID>, forWorkoutID workoutID: UUID) {
        let normalized = WorkoutTagAssignment.normalizedTagIDs(Array(tagIDs))
        tagAssignments.removeAll { $0.workoutID == workoutID }
        if !normalized.isEmpty {
            tagAssignments.append(WorkoutTagAssignment(workoutID: workoutID, tagIDs: normalized))
            sortAssignmentsDeterministically()
        }
    }

    public mutating func removeTagAssignment(forWorkoutID workoutID: UUID) {
        tagAssignments.removeAll { $0.workoutID == workoutID }
    }

    public mutating func sortAssignmentsDeterministically() {
        tagAssignments.sort { $0.workoutID.uuidString < $1.workoutID.uuidString }
    }

    /// Remove a tag definition and every reference (assignments + collection filters).
    public mutating func deleteTag(id: UUID) {
        tags.removeAll { $0.id == id }
        for index in tagAssignments.indices {
            tagAssignments[index].tagIDs.removeAll { $0 == id }
        }
        tagAssignments.removeAll { $0.isEmpty }
        for index in smartCollections.indices {
            smartCollections[index].query.filter.tags = Self.stripTag(
                id,
                from: smartCollections[index].query.filter.tags
            )
        }
        sortAssignmentsDeterministically()
    }

    private static func stripTag(_ id: UUID, from filter: WorkoutLibraryTagFilter) -> WorkoutLibraryTagFilter {
        switch filter {
        case .anyTags, .untaggedOnly:
            return filter
        case .selected(let tagIDs, let match):
            var remaining = tagIDs
            remaining.remove(id)
            if remaining.isEmpty {
                return .anyTags
            }
            return .selected(tagIDs: remaining, match: match)
        }
    }

    // MARK: - Route group helpers

    /// Assignment record for one workout, if assignment has run.
    public func routeGroupAssignment(forWorkoutID workoutID: UUID) -> WorkoutRouteGroupAssignment? {
        routeGroupAssignments.first { $0.workoutID == workoutID }
    }

    /// The group a workout belongs to, if any. A present record with a
    /// `nil` group ID deliberately belongs to no group.
    public func routeGroupID(forWorkoutID workoutID: UUID) -> UUID? {
        routeGroupAssignment(forWorkoutID: workoutID)?.groupID
    }

    /// Member workout IDs of one group, in library order.
    public func routeGroupMemberIDs(groupID: UUID) -> [UUID] {
        let memberSet = Set(
            routeGroupAssignments.compactMap { $0.groupID == groupID ? $0.workoutID : nil }
        )
        guard !memberSet.isEmpty else { return [] }
        return workoutIDs.filter { memberSet.contains($0) }
    }

    /// Replace or add one workout's assignment record (no group mutation).
    /// A record with a `nil` group ID is meaningful — evaluated and
    /// deliberately ungrouped — and is stored like any other.
    public mutating func setRouteGroupAssignment(_ assignment: WorkoutRouteGroupAssignment) {
        routeGroupAssignments.removeAll { $0.workoutID == assignment.workoutID }
        routeGroupAssignments.append(assignment)
        sortRouteGroupAssignmentsDeterministically()
    }

    public mutating func sortRouteGroupAssignmentsDeterministically() {
        routeGroupAssignments.sort { $0.workoutID.uuidString < $1.workoutID.uuidString }
    }

    /// Settles the route groups after an edit or a pass changed them: drops
    /// the records that name a missing group, so a later pass matches those
    /// workouts again, removes groups without members, clears a pin or
    /// summary of a workout that is not a member, and names new groups.
    mutating func settleRouteGroups() {
        let groupIDs = Set(routeGroups.map(\.id))
        routeGroupAssignments.removeAll { assignment in
            assignment.groupID.map { !groupIDs.contains($0) } ?? false
        }
        var groupIDByWorkoutID: [UUID: UUID] = [:]
        for assignment in routeGroupAssignments {
            groupIDByWorkoutID[assignment.workoutID] = assignment.groupID
        }
        let groupIDsWithMembers = Set(groupIDByWorkoutID.values)
        routeGroups.removeAll { !groupIDsWithMembers.contains($0.id) }
        for index in routeGroups.indices {
            let groupID = routeGroups[index].id
            if let pinned = routeGroups[index].pinnedRepresentativeWorkoutID,
               groupIDByWorkoutID[pinned] != groupID {
                routeGroups[index].pinnedRepresentativeWorkoutID = nil
            }
            if let summary = routeGroups[index].representativeSummary,
               groupIDByWorkoutID[summary.workoutID] != groupID {
                routeGroups[index].representativeSummary = nil
            }
        }
        WorkoutRouteGroup.materializeDerivedNames(in: &routeGroups)
        sortRouteGroupAssignmentsDeterministically()
    }
}
