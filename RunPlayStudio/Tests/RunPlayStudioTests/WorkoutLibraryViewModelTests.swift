import Foundation
import Synchronization
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct WorkoutLibraryViewModelTests {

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

    private nonisolated final class CallCounter: Sendable {
        private let count = Mutex(0)

        var value: Int {
            count.withLock { $0 }
        }

        func increment() {
            count.withLock { $0 += 1 }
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

    @Test func testReplaceLibraryBuildsEntriesAndReadyState() async {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let a = makeWorkout(name: "Alpha")
        let b = makeWorkout(name: "Bravo")
        vm.replaceLibrary(workouts: [a, b].summaries, favoriteIDs: [a.id])

        // Allow async query to publish.
        for _ in 0..<50 {
            if vm.loadState == .ready { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(vm.totalCount == 2)
        #expect(vm.entries.count == 2)
        #expect(vm.entries.first?.isFavorite == true)
        #expect(vm.loadState == .ready)
        #expect(Set(vm.resultIDs) == [a.id, b.id])
    }

    @Test func testEmptySearchState() async {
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
            #expect(q == "zzzz-no-match")
        } else {
            Issue.record("Expected emptySearch, got \(vm.loadState)")
        }
    }

    @Test func testEmptyLibraryState() {
        let vm = WorkoutLibraryViewModel(announcementPolicy: .silent())
        vm.replaceLibrary(workouts: [], favoriteIDs: [])
        #expect(vm.loadState == .emptyLibrary)
        #expect(vm.totalCount == 0)
    }

    @Test func testSmartCollectionManualQueryRestorationAndModified() async {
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
        #expect(vm.resultIDs == [b.id])

        vm.openSmartCollection(id: collection.id)
        for _ in 0..<50 {
            if vm.searchText == "race" { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.searchText == "race")
        #expect(vm.sort == .nameAZ)
        if case .smartCollection(let id, false) = vm.queryContext {
            #expect(id == collection.id)
        } else {
            Issue.record("Expected unmodified collection context")
        }

        vm.sourceFilter = .fit
        if case .smartCollection(_, true) = vm.queryContext {
            // modified
        } else {
            Issue.record("Expected modified collection")
        }

        vm.revertActiveCollection()
        if case .smartCollection(_, false) = vm.queryContext {
            #expect(vm.sourceFilter == .all)
        } else {
            Issue.record("Expected unmodified after revert")
        }

        vm.returnToManualQuery(clearSnapshot: true)
        #expect(vm.queryContext == .manual)
        #expect(vm.searchText == "jog")

        // Live manual edits must not be overwritten by a stale stash.
        vm.searchText = "edited-manual"
        vm.returnToManualQuery(clearSnapshot: true)
        #expect(vm.searchText == "edited-manual")
    }

    /// A tag deleted while a smart collection is open is still named by
    /// the stashed manual query. Returning to All Runs drops it, as deleting
    /// a tag does for the live filter, so the Tags subtitle and the results
    /// agree.
    @Test func testReturningToAllRunsDropsATagDeletedMeanwhile() {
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
        #expect(vm.tagFilter == .selected(tagIDs: [race.id], match: .all))

        vm.openSmartCollection(id: collection.id)
        vm.applyTagDefinitions([])
        vm.returnToManualQuery(clearSnapshot: true)
        #expect(vm.tagFilter == .anyTags)
    }

    /// A smart collection saved on a route group that was since merged or
    /// removed opens on Any Route, so the Route subtitle and the results
    /// agree. The collection stays unmodified.
    @Test func testOpeningACollectionOnARemovedGroupShowsAnyRoute() {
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
        #expect(vm.routeFilter == .anyRoute)
        #expect(vm.queryContext == .smartCollection(id: collection.id, isModified: false))
    }

    /// A route group merged or removed while a smart collection is open is
    /// reset in the restored filter, as the live route filter is.
    @Test func testRestoredRouteFilterOnARemovedGroupResets() {
        let kept = WorkoutRouteGroup(id: UUID(), name: "Lake", representativeSummary: nil)
        let removedID = UUID()
        #expect(
            WorkoutLibraryViewModel.droppingRemovedGroup(from: .group(removedID), known: [kept]) == .anyRoute
        )
        #expect(
            WorkoutLibraryViewModel.droppingRemovedGroup(from: .group(kept.id), known: [kept]) == .group(kept.id)
        )
        #expect(WorkoutLibraryViewModel.droppingRemovedGroup(from: .ungroupedOnly, known: []) == .ungroupedOnly)
    }

    @Test func testRenameWhileModifiedKeepsWorkingQueryAndModifiedFlag() async {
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
        #expect(vm.isCollectionModified)
        #expect(vm.sourceFilter == .fit)

        // Rename-only definition update (query unchanged on disk).
        var renamed = collection
        renamed.name = "Race Collection"
        vm.applySmartCollectionChange([renamed])

        #expect(vm.isCollectionModified)
        #expect(vm.sourceFilter == .fit)
        #expect(vm.activeSmartCollection?.name == "Race Collection")

        // Explicit update clears Modified after saving the working query.
        let saved = WorkoutSmartCollection(
            id: collection.id,
            name: "Race Collection",
            query: vm.currentSavedQuery()
        )
        vm.markActiveCollectionUpdated(saved)
        #expect(!vm.isCollectionModified)
        #expect(vm.sourceFilter == .fit)
    }

    @Test func testBulkTagChangeUpdatesEveryEntryWithASingleQuery() async {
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
        #expect(vm.loadState == .ready)
        let queriesBeforeChange = queries.value

        vm.applyBulkWorkoutTagChange(changes: [
            a.id: [tag.id],
            b.id: [tag.id],
        ])
        #expect(vm.entry(for: a.id)?.tagNames == ["Easy"])
        #expect(vm.entry(for: b.id)?.tagNames == ["Easy"])

        // One query for the whole change, not one for each workout.
        for _ in 0..<200 {
            if queries.value > queriesBeforeChange { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        // Let a second query start, if one was scheduled.
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(queries.value == queriesBeforeChange + 1)
        #expect(vm.loadState == .ready)
    }

    @Test func testTableSelectionIsSetAndRepairedOnFilter() async {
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
        #expect(vm.tableSelection == [a.id])
    }

    @Test func testTagRenameUpdatesSearchDocument() async {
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
        #expect(vm.resultIDs == [a.id])
    }

    @Test func testStaleResultSuppression() async {
        nonisolated final class Gate: Sendable {
            private struct State {
                var allowSecond = false
                var firstWaiting: CheckedContinuation<Void, Never>?
            }

            private let state = Mutex(State())

            func waitUntilReleased() async {
                await withCheckedContinuation { cont in
                    let resumeNow = state.withLock { state in
                        if state.allowSecond { return true }
                        state.firstWaiting = cont
                        return false
                    }
                    if resumeNow { cont.resume() }
                }
            }

            func release() {
                let waiting = state.withLock { state in
                    state.allowSecond = true
                    let waiting = state.firstWaiting
                    state.firstWaiting = nil
                    return waiting
                }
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
        #expect(vm.loadState == .ready)
        #expect(Set(vm.resultIDs) == [a.id, b.id])
        #expect(staleQueryReturns.value == 0)

        // The superseded query's result now arrives after the newer one.
        gate.release()
        for _ in 0..<200 {
            if staleQueryReturns.value == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(staleQueryReturns.value == 1)
        // Let a wrong publish of the late result land.
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(vm.totalCount == 2)
        #expect(vm.filteredCount == 2)
        #expect(Set(vm.resultIDs) == [a.id, b.id])
    }

    @Test func testFavoriteUpdateReindexes() async {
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
        #expect(vm.entries.first?.isFavorite == true)

        vm.favoriteFilter = .favoritesOnly
        for _ in 0..<50 {
            if vm.filteredCount == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.resultIDs == [a.id])
    }

    @Test func testShowAllFavoritesClearsPriorSearchAndFilters() async {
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

        #expect(vm.searchText == "")
        #expect(vm.favoriteFilter == .favoritesOnly)
        #expect(vm.sourceFilter == .all)
        #expect(vm.dateFilter == .allTime)
        #expect(vm.dataFilters == .none)
        #expect(vm.resultIDs == [favorite.id])
    }

    @Test func testMetadataRenameInvalidatesSearchDocument() async {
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
        #expect(vm.resultIDs == [a.id])
    }

    @Test func testDeletionRemovesEntry() async {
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
        #expect(vm.totalCount == 1)
        #expect(vm.resultIDs == [b.id])
        #expect(!vm.favoriteIDs.contains(a.id))
    }
}
