import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutTagQueryAndStateTests {

    @Test func testDeleteTagStripsAssignmentsAndCollectionFilters() {
        let workoutID = UUID()
        let tag = WorkoutTag(name: "Intervals", color: .orange)
        let other = WorkoutTag(name: "Easy", color: .green)
        let collection = WorkoutSmartCollection(
            name: "Hard",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [tag.id, other.id], match: .any)
                )
            )
        )
        var state = WorkoutLibraryState(
            workoutIDs: [workoutID],
            tags: [tag, other],
            tagAssignments: [WorkoutTagAssignment(workoutID: workoutID, tagIDs: [tag.id, other.id])],
            smartCollections: [collection]
        )
        state.deleteTag(id: tag.id)
        #expect(state.tags.map(\.id) == [other.id])
        #expect(state.tagAssignments.first?.tagIDSet == [other.id])
        if case .selected(let ids, _) = state.smartCollections[0].query.filter.tags {
            #expect(ids == [other.id])
        } else {
            Issue.record("Expected remaining selected tag")
        }
    }

    // MARK: - Query tag filters

    private func makeEntry(
        id: UUID = UUID(),
        favorite: Bool = false,
        tagIDs: Set<UUID> = [],
        tagNames: [String] = [],
        name: String = "Run",
        notes: String? = nil,
        source: WorkoutSource = .fit,
        hasHR: Bool = false
    ) -> WorkoutLibraryEntry {
        WorkoutLibraryEntry(
            id: id,
            libraryIndex: 0,
            isFavorite: favorite,
            displayName: name,
            metadataName: name,
            notes: notes,
            activityType: "running",
            deviceName: nil,
            source: source,
            importProvider: nil,
            originalFilename: nil,
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            totalDistanceMeters: 5000,
            activePaceSecondsPerKilometer: 300,
            totalElapsedSeconds: 1500,
            hasHeartRate: hasHR,
            hasCorrectedElevation: false,
            hasRecordedLaps: false,
            nameNotesRevision: "\(name)|\(notes ?? "")",
            tagIDs: tagIDs,
            tagNames: tagNames
        )
    }

    @Test func testTagNameSearch() async throws {
        let race = UUID()
        let entry = makeEntry(tagIDs: [race], tagNames: ["Race"], name: "Morning")
        let docs = [entry.id: WorkoutLibrarySearchDocument.make(from: entry)]
        let service = WorkoutLibraryQueryService()
        let result = try await service.execute(
            entries: [entry],
            documents: docs,
            query: WorkoutLibraryQuery(searchText: "race")
        )
        #expect(result.matchingIDs == [entry.id])
    }

    @Test func testSelectedAnyAndAllAndUntagged() async throws {
        let t1 = UUID()
        let t2 = UUID()
        let a = makeEntry(id: UUID(), tagIDs: [t1], tagNames: ["Race"])
        let b = makeEntry(id: UUID(), tagIDs: [t1, t2], tagNames: ["Race", "Easy"])
        let c = makeEntry(id: UUID(), tagIDs: [], tagNames: [])
        let entries = [a, b, c]
        let docs = Dictionary(uniqueKeysWithValues: entries.map {
            ($0.id, WorkoutLibrarySearchDocument.make(from: $0))
        })
        let service = WorkoutLibraryQueryService()

        let any = try await service.execute(
            entries: entries,
            documents: docs,
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [t1], match: .any))
            )
        )
        #expect(Set(any.matchingIDs) == [a.id, b.id])

        let all = try await service.execute(
            entries: entries,
            documents: docs,
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [t1, t2], match: .all))
            )
        )
        #expect(all.matchingIDs == [b.id])

        let untagged = try await service.execute(
            entries: entries,
            documents: docs,
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(tags: .untaggedOnly)
            )
        )
        #expect(untagged.matchingIDs == [c.id])

        let emptySelected = try await service.execute(
            entries: entries,
            documents: docs,
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [], match: .any))
            )
        )
        #expect(emptySelected.filteredCount == 3)
    }

    @Test func testTagFilterCombinesWithFavouriteAndSource() async throws {
        let tag = UUID()
        let a = makeEntry(favorite: true, tagIDs: [tag], tagNames: ["Race"], source: .fit)
        let b = makeEntry(favorite: false, tagIDs: [tag], tagNames: ["Race"], source: .gpx)
        let service = WorkoutLibraryQueryService()
        let docs = [
            a.id: WorkoutLibrarySearchDocument.make(from: a),
            b.id: WorkoutLibrarySearchDocument.make(from: b),
        ]
        let result = try await service.execute(
            entries: [a, b],
            documents: docs,
            query: WorkoutLibraryQuery(
                filter: WorkoutLibraryFilter(
                    favorite: .favoritesOnly,
                    source: .fit,
                    tags: .selected(tagIDs: [tag], match: .any)
                )
            )
        )
        #expect(result.matchingIDs == [a.id])
    }
}
