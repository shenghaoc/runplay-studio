import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutTagQueryAndManifestTests {

    // MARK: - Manifest round trip

    @Test func testTagAndCollectionManifestRoundTrip() throws {
        let workoutID = UUID()
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                searchText: "race",
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [tag.id], match: .any)
                ),
                sort: .dateNewest
            )
        )
        let original = WorkoutLibraryManifest(
            workoutIDs: [workoutID],
            selectedWorkoutID: workoutID,
            favoriteWorkoutIDs: [workoutID],
            tags: [tag],
            tagAssignments: [WorkoutTagAssignment(workoutID: workoutID, tagIDs: [tag.id])],
            smartCollections: [collection]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutLibraryManifest.self, from: data)
        #expect(decoded.tags == [tag])
        #expect(decoded.tagAssignments.first?.tagIDs == [tag.id])
        #expect(decoded.smartCollections.first?.name == "Races")
        #expect(decoded.favoriteWorkoutIDs == [workoutID])
    }

    @Test func testManifestDecodeCapsOrganizationArrays() throws {
        let workoutID = UUID()
        let tags = (0...WorkoutLibraryManifest.ResourceLimits.maxTags).map { index in
            WorkoutTag(name: "Tag " + String(index))
        }
        let tagIDs = (0..<(WorkoutTagPolicy.default.maxTagsPerWorkout + 1)).map { _ in UUID() }
        let assignment = WorkoutTagAssignment(workoutID: workoutID, tagIDs: tagIDs)
        let collections = (0...WorkoutLibraryManifest.ResourceLimits.maxSmartCollections).map { index in
            WorkoutSmartCollection(name: "Collection " + String(index), query: WorkoutLibrarySavedQuery())
        }
        let original = WorkoutLibraryManifest(
            workoutIDs: [workoutID],
            tags: tags,
            tagAssignments: [assignment],
            smartCollections: collections
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkoutLibraryManifest.self, from: data)

        #expect(decoded.tags.count == WorkoutLibraryManifest.ResourceLimits.maxTags)
        #expect(
            decoded.tagAssignments.first?.tagIDs.count == WorkoutLibraryManifest.ResourceLimits.maxTagIDsPerAssignment
        )
        #expect(
            decoded.smartCollections.count == WorkoutLibraryManifest.ResourceLimits.maxSmartCollections
        )
    }


    @Test func testRepairRemovesMissingWorkoutAssignments() {
        let workoutID = UUID()
        let tag = WorkoutTag(name: "Easy", color: .green)
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [workoutID],
            tags: [tag],
            tagAssignments: [
                WorkoutTagAssignment(workoutID: workoutID, tagIDs: [tag.id]),
                WorkoutTagAssignment(workoutID: UUID(), tagIDs: [tag.id]),
            ]
        )
        _ = manifest.repairOrganization()
        #expect(manifest.tagAssignments.count == 1)
        #expect(manifest.tagAssignments.first?.workoutID == workoutID)
    }

    @Test func testRepairRemovesMissingTagReferencesAndEmptiesCollectionTagFilter() {
        let missingTag = UUID()
        let collection = WorkoutSmartCollection(
            name: "Tagged",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [missingTag], match: .all)
                )
            )
        )
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [UUID()],
            tags: [],
            smartCollections: [collection]
        )
        let report = manifest.repairOrganization()
        #expect(!report.isEmpty)
        if case .anyTags = manifest.smartCollections[0].query.filter.tags {
            // ok
        } else {
            Issue.record("Expected anyTags after repair")
        }
    }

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
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [workoutID],
            tags: [tag, other],
            tagAssignments: [WorkoutTagAssignment(workoutID: workoutID, tagIDs: [tag.id, other.id])],
            smartCollections: [collection]
        )
        manifest.deleteTag(id: tag.id)
        #expect(manifest.tags.map(\.id) == [other.id])
        #expect(manifest.tagAssignments.first?.tagIDSet == [other.id])
        if case .selected(let ids, _) = manifest.smartCollections[0].query.filter.tags {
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
            manifestIndex: 0,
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
