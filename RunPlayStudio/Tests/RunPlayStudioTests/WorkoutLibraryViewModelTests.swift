import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class WorkoutLibraryViewModelTests: XCTestCase {

    private struct ControllableQueryService: WorkoutLibraryQuerying {
        let handler: @Sendable (
            [WorkoutLibraryEntry],
            [UUID: WorkoutLibrarySearchDocument],
            WorkoutLibraryQuery
        ) async throws -> WorkoutLibraryQueryResult

        func execute(
            entries: [WorkoutLibraryEntry],
            documents: [UUID: WorkoutLibrarySearchDocument],
            query: WorkoutLibraryQuery
        ) async throws -> WorkoutLibraryQueryResult {
            try await handler(entries, documents, query)
        }
    }

    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }

    private func makeWorkout(
        id: UUID = UUID(),
        name: String,
        notes: String? = nil,
        start: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> RunWorkout {
        RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, notes: notes, startDate: start),
            source: .gpx,
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_800)
        )
    }

    func testReplaceLibraryBuildsEntriesAndReadyState() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Alpha")
        let b = makeWorkout(name: "Bravo")
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [a.id])

        // Allow async query to publish.
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(vm.totalCount, 2)
        XCTAssertEqual(vm.entries.count, 2)
        XCTAssertTrue(vm.entries.first?.isFavorite == true)
        XCTAssertEqual(vm.loadState, .ready)
        XCTAssertEqual(Set(vm.resultIDs), [a.id, b.id])
    }

    func testEmptySearchState() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Only")
        vm.replaceLibrary(workouts: [a].summaries, favoriteIDs: [])
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.searchText = "zzzz-no-match"
        for _ in 0..<50 {
            if case .emptySearch = vm.loadState { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        if case .emptySearch(let q) = vm.loadState {
            XCTAssertEqual(q, "zzzz-no-match")
        } else {
            XCTFail("Expected emptySearch, got \(vm.loadState)")
        }
    }

    func testEmptyLibraryState() {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        vm.replaceLibrary(workouts: [], favoriteIDs: [])
        XCTAssertEqual(vm.loadState, .emptyLibrary)
        XCTAssertEqual(vm.totalCount, 0)
    }

    func testSmartCollectionManualQueryRestorationAndModified() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Race Day")
        let b = makeWorkout(name: "Easy Jog")
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                searchText: "race",
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [tag.id], match: .any)
                ),
                sort: .nameAZ
            )
        )
        let org = WorkoutLibraryOrganizationSnapshot(
            tags: [tag],
            tagAssignments: [WorkoutTagAssignment(workoutID: a.id, tagIDs: [tag.id])],
            smartCollections: [collection]
        )
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [], organization: org)

        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.searchText = "jog"
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.resultIDs, [b.id])

        vm.openSmartCollection(id: collection.id)
        for _ in 0..<50 {
            if vm.searchText == "race" { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.searchText, "race")
        XCTAssertEqual(vm.sort, .nameAZ)
        if case .smartCollection(let id, false) = vm.queryContext {
            XCTAssertEqual(id, collection.id)
        } else {
            XCTFail("Expected unmodified collection context")
        }

        vm.sourceFilter = .fit
        if case .smartCollection(_, true) = vm.queryContext {
            // modified
        } else {
            XCTFail("Expected modified collection")
        }

        vm.revertActiveCollection()
        if case .smartCollection(_, false) = vm.queryContext {
            XCTAssertEqual(vm.sourceFilter, .all)
        } else {
            XCTFail("Expected unmodified after revert")
        }

        vm.returnToManualQuery(clearSnapshot: true)
        XCTAssertEqual(vm.queryContext, .manual)
        XCTAssertEqual(vm.searchText, "jog")

        // Live manual edits must not be overwritten by a stale stash.
        vm.searchText = "edited-manual"
        vm.returnToManualQuery(clearSnapshot: true)
        XCTAssertEqual(vm.searchText, "edited-manual")
    }

    /// A tag deleted while a smart collection is open is still named by
    /// the stashed manual query. Returning to All Runs drops it, as deleting
    /// a tag does for the live filter, so the Tags subtitle and the results
    /// agree.
    func testReturningToAllRunsDropsATagDeletedMeanwhile() {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let run = makeWorkout(name: "Hill Run")
        let hills = WorkoutTag(name: "Hills", color: .green)
        let race = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [race.id], match: .any)))
        )
        vm.replaceLibrary(
            workouts: [run].summaries,
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(tags: [hills, race], smartCollections: [collection])
        )
        vm.tagFilter = .selected(tagIDs: [hills.id, race.id], match: .all)

        vm.openSmartCollection(id: collection.id)
        vm.applyTagDefinitions([race])
        vm.returnToManualQuery(clearSnapshot: true)
        XCTAssertEqual(vm.tagFilter, .selected(tagIDs: [race.id], match: .all))

        vm.openSmartCollection(id: collection.id)
        vm.applyTagDefinitions([])
        vm.returnToManualQuery(clearSnapshot: true)
        XCTAssertEqual(vm.tagFilter, .anyTags)
    }

    /// A smart collection saved on a route group that was since merged or
    /// removed opens on Any Route, so the Route subtitle and the results
    /// agree. The collection stays unmodified.
    func testOpeningACollectionOnARemovedGroupShowsAnyRoute() {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let collection = WorkoutSmartCollection(
            name: "Old Loop",
            query: WorkoutLibrarySavedQuery(filter: WorkoutLibraryFilter(route: .group(UUID())))
        )
        vm.replaceLibrary(
            workouts: [makeWorkout(name: "Loop")].summaries,
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(smartCollections: [collection])
        )

        vm.openSmartCollection(id: collection.id)
        XCTAssertEqual(vm.routeFilter, .anyRoute)
        XCTAssertEqual(vm.queryContext, .smartCollection(id: collection.id, isModified: false))
    }

    /// A route group merged or removed while a smart collection is open is
    /// reset in the restored filter, as the live route filter is.
    func testRestoredRouteFilterOnARemovedGroupResets() {
        let kept = WorkoutRouteGroup(id: UUID(), name: "Lake", representativeSummary: nil)
        let removedID = UUID()
        XCTAssertEqual(
            WorkoutLibraryViewModel.droppingRemovedGroup(from: .group(removedID), known: [kept]),
            .anyRoute
        )
        XCTAssertEqual(
            WorkoutLibraryViewModel.droppingRemovedGroup(from: .group(kept.id), known: [kept]),
            .group(kept.id)
        )
        XCTAssertEqual(WorkoutLibraryViewModel.droppingRemovedGroup(from: .ungroupedOnly, known: []), .ungroupedOnly)
    }

    func testRenameWhileModifiedKeepsWorkingQueryAndModifiedFlag() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Race Day")
        let tag = WorkoutTag(name: "Race", color: .red)
        let collection = WorkoutSmartCollection(
            name: "Races",
            query: WorkoutLibrarySavedQuery(
                searchText: "race",
                filter: WorkoutLibraryFilter(
                    tags: .selected(tagIDs: [tag.id], match: .any)
                ),
                sort: .nameAZ
            )
        )
        vm.replaceLibrary(
            workouts: [a].summaries,
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(
                tags: [tag],
                tagAssignments: [WorkoutTagAssignment(workoutID: a.id, tagIDs: [tag.id])],
                smartCollections: [collection]
            )
        )
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.openSmartCollection(id: collection.id)
        vm.sourceFilter = .fit
        XCTAssertTrue(vm.isCollectionModified)
        XCTAssertEqual(vm.sourceFilter, .fit)

        // Rename-only definition update (query unchanged on disk).
        var renamed = collection
        renamed.name = "Race Collection"
        vm.applySmartCollectionChange([renamed])

        XCTAssertTrue(vm.isCollectionModified)
        XCTAssertEqual(vm.sourceFilter, .fit)
        XCTAssertEqual(vm.activeSmartCollection?.name, "Race Collection")

        // Explicit update clears Modified after saving the working query.
        let saved = WorkoutSmartCollection(
            id: collection.id,
            name: "Race Collection",
            query: vm.currentSavedQuery()
        )
        vm.markActiveCollectionUpdated(saved)
        XCTAssertFalse(vm.isCollectionModified)
        XCTAssertEqual(vm.sourceFilter, .fit)
    }

    func testBulkTagChangeUpdatesEveryEntryWithASingleQuery() async {
        let queries = CallCounter()
        let service = ControllableQueryService { entries, _, query in
            queries.increment()
            return WorkoutLibraryQueryResult(
                matchingIDs: entries.map(\.id),
                totalCount: entries.count,
                filteredCount: entries.count,
                query: query
            )
        }
        let vm = WorkoutLibraryViewModel(queryService: service, announcementPolicy: .silent())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        let tag = WorkoutTag(name: "Easy", color: .green)
        vm.replaceLibrary(
            workouts: [a, b].summaries,
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(tags: [tag])
        )
        for _ in 0..<200 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.loadState, .ready)
        let queriesBeforeChange = queries.value

        vm.applyBulkWorkoutTagChange(changes: [
            a.id: [tag.id],
            b.id: [tag.id],
        ])
        XCTAssertEqual(vm.entry(for: a.id)?.tagNames, ["Easy"])
        XCTAssertEqual(vm.entry(for: b.id)?.tagNames, ["Easy"])

        // One query for the whole change, not one for each workout.
        for _ in 0..<200 {
            if queries.value > queriesBeforeChange { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        // Let a second query start, if one was scheduled.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(queries.value, queriesBeforeChange + 1)
        XCTAssertEqual(vm.loadState, .ready)
    }

    func testTableSelectionIsSetAndRepairedOnFilter() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Alpha")
        let b = makeWorkout(name: "Bravo")
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [])
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        vm.tableSelection = [a.id, b.id]
        vm.searchText = "Alpha"
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.tableSelection, [a.id])
    }

    func testTagRenameUpdatesSearchDocument() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Morning")
        let tag = WorkoutTag(name: "Race", color: .red)
        vm.replaceLibrary(
            workouts: [a].summaries,
            favoriteIDs: [],
            organization: WorkoutLibraryOrganizationSnapshot(
                tags: [tag],
                tagAssignments: [WorkoutTagAssignment(workoutID: a.id, tagIDs: [tag.id])]
            )
        )
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        var renamed = tag
        renamed.name = "Competition"
        vm.applyTagDefinitions([renamed])
        vm.searchText = "competition"
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.resultIDs, [a.id])
    }

    func testStaleResultSuppression() async {
        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var allowSecond = false
            private var firstWaiting: CheckedContinuation<Void, Never>?

            func waitUntilReleased() async {
                await withCheckedContinuation { cont in
                    lock.lock()
                    if allowSecond {
                        lock.unlock()
                        cont.resume()
                    } else {
                        firstWaiting = cont
                        lock.unlock()
                    }
                }
            }

            func release() {
                lock.lock()
                allowSecond = true
                let waiting = firstWaiting
                firstWaiting = nil
                lock.unlock()
                waiting?.resume()
            }
        }

        let gate = Gate()
        let staleQueryReturns = CallCounter()
        // Hold the superseded one-workout query until the test releases it.
        let service = ControllableQueryService { entries, _, query in
            if entries.count == 1 {
                await gate.waitUntilReleased()
                staleQueryReturns.increment()
            }
            return WorkoutLibraryQueryResult(
                matchingIDs: entries.map(\.id),
                totalCount: entries.count,
                filteredCount: entries.count,
                query: query
            )
        }

        let vm = WorkoutLibraryViewModel(queryService: service, announcementPolicy: .silent())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        vm.replaceLibrary(workouts: [a].summaries, favoriteIDs: [])
        // Immediately supersede.
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [])

        for _ in 0..<200 {
            if vm.resultIDs.count == 2, vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.loadState, .ready)
        XCTAssertEqual(Set(vm.resultIDs), [a.id, b.id])
        XCTAssertEqual(staleQueryReturns.value, 0)

        // The superseded query's result now arrives after the newer one.
        gate.release()
        for _ in 0..<200 {
            if staleQueryReturns.value == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(staleQueryReturns.value, 1)
        // Let a wrong publish of the late result land.
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(vm.totalCount, 2)
        XCTAssertEqual(vm.filteredCount, 2)
        XCTAssertEqual(Set(vm.resultIDs), [a.id, b.id])
    }

    func testFavoriteUpdateReindexes() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "A")
        vm.replaceLibrary(workouts: [a].summaries, favoriteIDs: [])
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.applyFavoriteChange(workoutID: a.id, isFavorite: true)
        for _ in 0..<50 {
            if vm.entries.first?.isFavorite == true { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.entries.first?.isFavorite == true)

        vm.favoriteFilter = .favoritesOnly
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.resultIDs, [a.id])
    }

    func testShowAllFavoritesClearsPriorSearchAndFilters() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let favorite = makeWorkout(name: "Favourite")
        let other = makeWorkout(name: "Other")
        vm.replaceLibrary(workouts: [favorite, other].summaries, favoriteIDs: [favorite.id])
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.searchText = "does-not-match"
        vm.sourceFilter = .fit
        vm.dateFilter = .last30Days
        vm.dataFilters = WorkoutLibraryDataFilters(requiresHeartRate: true)

        vm.showAllFavorites()

        for _ in 0..<50 {
            if vm.resultIDs == [favorite.id] { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(vm.searchText, "")
        XCTAssertEqual(vm.favoriteFilter, .favoritesOnly)
        XCTAssertEqual(vm.sourceFilter, .all)
        XCTAssertEqual(vm.dateFilter, .allTime)
        XCTAssertEqual(vm.dataFilters, .none)
        XCTAssertEqual(vm.resultIDs, [favorite.id])
    }

    func testMetadataRenameInvalidatesSearchDocument() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Original")
        vm.replaceLibrary(workouts: [a].summaries, favoriteIDs: [])
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        var updated = a
        updated.metadata.name = "Renamed Unique"
        vm.applyWorkoutUpdate(WorkoutSummary(updated))

        vm.searchText = "Unique"
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.resultIDs, [a.id])
    }

    func testDeletionRemovesEntry() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "A")
        let b = makeWorkout(name: "B")
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [a.id])
        for _ in 0..<50 {
            if vm.totalCount == 2 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        vm.removeWorkout(id: a.id)
        for _ in 0..<50 {
            if vm.totalCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(vm.totalCount, 1)
        XCTAssertEqual(vm.resultIDs, [b.id])
        XCTAssertFalse(vm.favoriteIDs.contains(a.id))
    }
}
