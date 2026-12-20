import Foundation
import Testing
@testable import RunPlayCore

@Suite final class WorkoutTagStoreActorTests {
    private let tempRoot: URL
    private let actor: WorkoutLibraryStoreActor

    init() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("TagActor-\(UUID().uuidString)", isDirectory: true)
        let store = FileWorkoutLibraryStore(rootURL: tempRoot)
        try store.ensureDirectoriesExist()
        actor = WorkoutLibraryStoreActor(store: store)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeWorkout(name: String = "Seed") -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return RunWorkout(
            id: UUID(),
            metadata: WorkoutMetadata(name: name, startDate: start),
            source: .json,
            routePoints: [
                RoutePoint(
                    timestamp: start,
                    latitude: 37,
                    longitude: -122,
                    altitudeMeters: 10,
                    distanceFromStartMeters: 0,
                    elapsedSeconds: 0
                )
            ],
            summary: RunSummary(totalDistanceMeters: 1000, totalElapsedSeconds: 300)
        )
    }

    private func seedWorkout() async throws -> RunWorkout {
        let workout = makeWorkout()
        try await actor.addWorkout(workout, select: true)
        return workout
    }

    @Test func testCreateRenameRecolorDeleteTag() async throws {
        let workout = try await seedWorkout()
        let tag = try await actor.createTag(name: "Race", color: .red)
        #expect(tag.name == "Race")

        let renamed = try await actor.updateTag(id: tag.id, name: "Race Day", color: .orange)
        #expect(renamed.id == tag.id)
        #expect(renamed.name == "Race Day")
        #expect(renamed.color == .orange)

        try await actor.setTags([tag.id], forWorkoutID: workout.id)
        try await actor.deleteTag(id: tag.id)

        let loaded = await actor.loadLibrary()
        guard case .workouts(_, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(org.tags.isEmpty)
        #expect(org.tagAssignments.isEmpty)
    }

    @Test func testDuplicateNameRejected() async throws {
        _ = try await seedWorkout()
        _ = try await actor.createTag(name: "Easy", color: .green)
        do {
            _ = try await actor.createTag(name: "easy", color: .blue)
            Issue.record("expected duplicate failure")
        } catch let error as WorkoutLibraryStoreError {
            if case .invalidTag = error {
                // ok
            } else {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func testCreateLimitsUseStoreErrorSurface() async throws {
        _ = try await seedWorkout()

        do {
            _ = try await actor.createTag(
                name: "Too Many",
                color: .blue,
                policy: WorkoutTagPolicy(maxTags: 0)
            )
            Issue.record("expected tag limit failure")
        } catch let error as WorkoutLibraryStoreError {
            guard case .invalidTag = error else {
                Issue.record("unexpected \(String(describing: error))"); return
            }
        }

        do {
            _ = try await actor.createSmartCollection(
                name: "Too Many Collections",
                query: WorkoutLibrarySavedQuery(),
                policy: WorkoutSmartCollectionPolicy(maxCollections: 0)
            )
            Issue.record("expected collection limit failure")
        } catch let error as WorkoutLibraryStoreError {
            guard case .invalidSmartCollection = error else {
                Issue.record("unexpected \(String(describing: error))"); return
            }
        }
    }

    @Test func testBulkUpdateTagsOneWrite() async throws {
        let a = try await seedWorkout()
        let b = makeWorkout(name: "B")
        try await actor.addWorkout(b, select: false)
        let tag = try await actor.createTag(name: "Marathon", color: .purple)

        try await actor.updateTags(
            workoutIDs: [a.id, b.id],
            addTagIDs: [tag.id],
            removeTagIDs: []
        )

        let loaded = await actor.loadLibrary()
        guard case .workouts(_, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(org.tagAssignments.count == 2)
        #expect(org.tagAssignments.allSatisfy { $0.tagIDSet == [tag.id] })
    }

    @Test func testDeleteWorkoutRemovesAssignment() async throws {
        let workout = try await seedWorkout()
        let tag = try await actor.createTag(name: "Travel", color: .cyan)
        try await actor.setTags([tag.id], forWorkoutID: workout.id)
        _ = try await actor.deleteWorkout(id: workout.id, newSelectedID: nil)

        let store = FileWorkoutLibraryStore(rootURL: tempRoot)
        let manifest = try store.loadManifest()
        #expect(manifest.tagAssignments.isEmpty)
        #expect(manifest.tags.count == 1)
    }

    @Test func testSmartCollectionCRUDAndRelativeDate() async throws {
        _ = try await seedWorkout()
        let query = WorkoutLibrarySavedQuery(
            searchText: "",
            filter: WorkoutLibraryFilter(date: .last30Days),
            sort: .dateNewest
        )
        let collection = try await actor.createSmartCollection(name: "Recent", query: query)
        #expect(collection.query.filter.date == .last30Days)

        let updated = try await actor.updateSmartCollection(
            id: collection.id,
            name: "Last 30",
            query: query
        )
        #expect(updated.id == collection.id)
        #expect(updated.name == "Last 30")

        try await actor.deleteSmartCollection(id: collection.id)
        let loaded = await actor.loadLibrary()
        guard case .workouts(_, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(org.smartCollections.isEmpty)
    }

    @Test func testDeleteTagRepairsCollectionFilter() async throws {
        _ = try await seedWorkout()
        let tag = try await actor.createTag(name: "Race", color: .red)
        let query = WorkoutLibrarySavedQuery(
            filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [tag.id], match: .any))
        )
        _ = try await actor.createSmartCollection(name: "Races", query: query)
        try await actor.deleteTag(id: tag.id)

        let loaded = await actor.loadLibrary()
        guard case .workouts(_, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(org.smartCollections.count == 1)
        if case .anyTags = org.smartCollections[0].query.filter.tags {
            // ok
        } else {
            Issue.record("expected anyTags after tag deletion")
        }
    }

    @Test func testMissingWorkoutTagAssignmentFails() async throws {
        _ = try await seedWorkout()
        let tag = try await actor.createTag(name: "X", color: .gray)
        do {
            try await actor.setTags([tag.id], forWorkoutID: UUID())
            Issue.record("expected missing workout")
        } catch let error as WorkoutLibraryStoreError {
            if case .workoutNotInLibrary = error {
                // ok
            } else {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func testImportPreservesTags() async throws {
        let workout = try await seedWorkout()
        let tag = try await actor.createTag(name: "Keep", color: .blue)
        try await actor.setTags([tag.id], forWorkoutID: workout.id)
        let collection = try await actor.createSmartCollection(
            name: "All",
            query: WorkoutLibrarySavedQuery()
        )

        let extra = makeWorkout(name: "Extra")
        try await actor.addWorkout(extra, select: false)

        let loaded = await actor.loadLibrary()
        guard case .workouts(let workouts, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(workouts.count == 2)
        #expect(org.tags.map(\.id) == [tag.id])
        #expect(org.tagAssignments.count == 1)
        #expect(org.smartCollections.map(\.id) == [collection.id])
    }

    @Test func testReorderTags() async throws {
        _ = try await seedWorkout()
        let a = try await actor.createTag(name: "A", color: .blue)
        let b = try await actor.createTag(name: "B", color: .green)
        try await actor.reorderTags([b.id, a.id])
        let loaded = await actor.loadLibrary()
        guard case .workouts(_, _, _, let org, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(org.tags.map(\.id) == [b.id, a.id])
    }
}
