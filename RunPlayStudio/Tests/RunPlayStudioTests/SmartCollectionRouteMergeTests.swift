import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Opening or managing a saved collection after its route group was merged
/// keeps the rewritten filter.
@Suite final class SmartCollectionRouteMergeTests {
    private let root: URL
    private let store: SwiftDataWorkoutLibraryStore

    private struct SeededLibrary {
        let actor: WorkoutLibraryStoreActor
        let runA: RunWorkout
        let runB: RunWorkout
        let groupA: WorkoutRouteGroup
        let groupB: WorkoutRouteGroup
        let collection: WorkoutSmartCollection
    }

    init() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartCollectionRouteMergeTests-\(UUID())")
        store = SwiftDataWorkoutLibraryStore(rootURL: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(index: Int) -> RunWorkout {
        RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: index)
    }

    private func seed() async throws -> SeededLibrary {
        let runA = makeWorkout(index: 0)
        let runB = makeWorkout(index: 1)
        let groupA = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 10,
            totalDistanceMeters: 5_000,
            name: "Group A"
        )
        let groupB = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 200,
            totalDistanceMeters: 5_000,
            name: "Group B"
        )
        try store.save(WorkoutLibraryState(
            workoutIDs: [runA.id, runB.id],
            routeGroups: [groupA, groupB],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: runA.id, groupID: groupA.id),
                WorkoutRouteGroupAssignment(workoutID: runB.id, groupID: groupB.id)
            ]
        ), writing: [runA, runB])
        let actor = WorkoutLibraryStoreActor(store: store)
        let collection = try await actor.createSmartCollection(
            name: "Group A runs",
            query: WorkoutLibrarySavedQuery(
                filter: WorkoutLibraryFilter(route: .group(groupA.id))
            ),
            policy: .default
        )
        return SeededLibrary(
            actor: actor,
            runA: runA,
            runB: runB,
            groupA: groupA,
            groupB: groupB,
            collection: collection
        )
    }

    private func startedAppState(_ seeded: SeededLibrary) async -> AppState {
        let appState = AppState(
            storeActor: seeded.actor,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        return appState
    }

    @Test func testOpeningACollectionAfterItsGroupMergeFiltersByTargetGroup() async throws {
        let seeded = try await seed()
        try await seeded.actor.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)

        let load = await seeded.actor.loadLibrary()
        guard case .workouts(let workouts, _, _, let organization, _) = load else {
            Issue.record("Expected a loaded library, got \(load)")
            return
        }
        let collection = try #require(organization.smartCollections.first)
        let viewModel = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let (publishedStream, publishedContinuation) = AsyncStream<Void>.makeStream()
        var publications = publishedStream.makeAsyncIterator()
        viewModel.onQueryPublished = { publishedContinuation.yield() }

        viewModel.replaceLibrary(
            workouts: workouts,
            favoriteIDs: [],
            organization: organization
        )
        _ = await publications.next()
        viewModel.openSmartCollection(id: collection.id)
        _ = await publications.next()

        #expect(viewModel.routeFilter == .group(seeded.groupB.id))
        #expect(Set(viewModel.resultIDs) == [seeded.runA.id, seeded.runB.id])
        #expect(!viewModel.resultIDs.isEmpty)
    }

    /// A Studio merge refreshes the cached smart collections and then hands
    /// them to the library view. Opening the collection therefore filters by
    /// the surviving group without a reload.
    @Test func testStudioMergeAdoptsTheRewrittenCollectionWithoutAReload() async throws {
        let seeded = try await seed()
        let appState = AppState(
            storeActor: seeded.actor,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        #expect(
            appState.libraryOrganization.smartCollections.first?.query.filter.route == .group(seeded.groupA.id)
        )

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        #expect(
            appState.libraryOrganization.smartCollections.first?.query.filter.route == .group(seeded.groupB.id)
        )
        #expect(
            appState.workoutLibrary.smartCollections.first?.query.filter.route == .group(seeded.groupB.id)
        )
        let collection = try #require(appState.libraryOrganization.smartCollections.first)
        appState.workoutLibrary.openSmartCollection(id: collection.id)
        #expect(appState.workoutLibrary.routeFilter == .group(seeded.groupB.id))
    }

    /// Renaming from a cached collection copy must keep the stored query: a
    /// merge has already rewritten its route filter, and sending the stale
    /// copy's query back would undo that redirect.
    @Test func testRenamingACollectionFromAStaleCopyKeepsItsMergedRouteFilter() async throws {
        let seeded = try await seed()
        let appState = AppState(
            storeActor: seeded.actor,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let staleCopy = try #require(appState.libraryOrganization.smartCollections.first)

        // Merge through the store without refreshing Studio's cached copy.
        try await seeded.actor.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )
        let renamed = await appState.libraryOrganization.updateSmartCollection(
            id: staleCopy.id,
            name: "Renamed",
            query: staleCopy.query
        )

        #expect(renamed?.name == "Renamed")
        #expect(renamed?.query.filter.route == .group(seeded.groupB.id))
        let load = await seeded.actor.loadLibrary()
        guard case .workouts(_, _, _, let organization, _) = load else {
            Issue.record("Expected a loaded library, got \(load)")
            return
        }
        let reloaded = try #require(organization.smartCollections.first)
        #expect(reloaded.name == "Renamed")
        #expect(reloaded.query.filter.route == .group(seeded.groupB.id))
    }

    @Test func testMergeRedirectsLiveLibraryAndHeatmapRouteFilters() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)
        appState.personalHeatmap.routeFilter = .group(seeded.groupA.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        #expect(appState.workoutLibrary.routeFilter == .group(seeded.groupB.id))
        #expect(appState.personalHeatmap.routeFilter == .group(seeded.groupB.id))
    }

    @Test func testReturningToStashedManualQueryAfterMergeRedirectsToTarget() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let collection = try #require(appState.workoutLibrary.smartCollections.first)
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)
        appState.workoutLibrary.openSmartCollection(id: collection.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )
        appState.workoutLibrary.returnToManualQuery(clearSnapshot: true)

        #expect(appState.workoutLibrary.routeFilter == .group(seeded.groupB.id))
    }

    @Test func testUpdatingModifiedCollectionAfterMergeKeepsTargetRouteFilter() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let collection = try #require(appState.workoutLibrary.smartCollections.first)
        appState.workoutLibrary.openSmartCollection(id: collection.id)
        appState.workoutLibrary.searchText = "Group"
        #expect(
            appState.workoutLibrary.queryContext == .smartCollection(id: collection.id, isModified: true)
        )

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        #expect(appState.workoutLibrary.routeFilter == .group(seeded.groupB.id))
        let updated = await appState.libraryOrganization.updateActiveSmartCollectionFromCurrentQuery()
        #expect(updated)
        let stored = try #require(try store.loadState()?.smartCollections.first)
        #expect(stored.query.filter.route == .group(seeded.groupB.id))
    }

    @Test func testMergingSelectedRouteGroupSelectsTarget() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let routes = appState.routeGroupsViewModel
        routes.refresh(
            workouts: appState.workouts,
            organization: appState.currentOrganizationSnapshot()
        )
        routes.selectedGroupID = seeded.groupA.id
        #expect(routes.selectedGroupID == seeded.groupA.id)

        await routes.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)

        #expect(routes.selectedGroupID == seeded.groupB.id)
    }

    // MARK: - Undo

    private func undoManager(for appState: AppState) -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        appState.libraryUndo.undoManager = manager
        return manager
    }

    private func saved() throws -> WorkoutLibraryState {
        try #require(try store.loadState())
    }

    @Test func testAMergeIsUndoneAndRedone() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let routes = appState.routeGroupsViewModel
        routes.refreshRouteGroups()
        let (source, target) = (seeded.groupA.id, seeded.groupB.id)
        routes.selectedGroupID = source
        appState.workoutLibrary.routeFilter = .group(source)
        appState.personalHeatmap.routeFilter = .group(source)
        let before = try saved()

        await routes.mergeRouteGroups(sourceID: source, into: target)
        let merged = try saved()
        #expect(manager.undoActionName == "Merge Routes")

        for _ in 0..<2 {
            manager.undo()
            await appState.libraryUndo.waitForSteps()
            #expect(try saved() == before)
            #expect(routes.selectedGroupID == source)
            #expect(routes.rows.count == 2)
            #expect(appState.workoutLibrary.routeFilter == .group(source))
            #expect(appState.personalHeatmap.routeFilter == .group(source))
            #expect(appState.workoutLibrary.smartCollections.first?.query.filter.route == .group(source))

            manager.redo()
            await appState.libraryUndo.waitForSteps()
            #expect(try saved() == merged)
            #expect(routes.selectedGroupID == target)
            #expect(appState.workoutLibrary.routeFilter == .group(target))
            #expect(appState.personalHeatmap.routeFilter == .group(target))
        }
    }

    /// The user looked at other routes after the merge. Undo leaves that.
    @Test func testUndoingAMergeKeepsARouteChosenSince() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)
        appState.workoutLibrary.routeFilter = .anyRoute
        manager.undo()
        await appState.libraryUndo.waitForSteps()

        #expect(appState.workoutLibrary.routeFilter == .anyRoute)
    }

    /// The merge redirected the All Runs filter, and a collection opened since
    /// put it aside. Undo must reach it there.
    @Test func testUndoingAMergeRestoresTheAllRunsFilterBehindAnOpenCollection() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let library = appState.workoutLibrary
        library.routeFilter = .group(seeded.groupA.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)
        library.openSmartCollection(id: seeded.collection.id)
        manager.undo()
        await appState.libraryUndo.waitForSteps()
        library.returnToManualQuery(clearSnapshot: true)

        #expect(library.routeFilter == .group(seeded.groupA.id))
    }

    /// The user chose the target in All Runs before the collection opened. The
    /// merge did not change that choice, so undo must not either.
    @Test func testUndoingAMergeKeepsTheAllRunsFilterPutAsideBefore() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let library = appState.workoutLibrary
        library.routeFilter = .group(seeded.groupB.id)
        library.openSmartCollection(id: seeded.collection.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)
        manager.undo()
        await appState.libraryUndo.waitForSteps()
        #expect(library.routeFilter == .group(seeded.groupA.id))
        library.returnToManualQuery(clearSnapshot: true)

        #expect(library.routeFilter == .group(seeded.groupB.id))
    }

    /// The open collection names a route that is gone, so it shows every run.
    /// The undo of another edit must not filter by the missing route.
    @Test func testAnUndoKeepsAnyRouteForACollectionOfADeletedRoute() async throws {
        let seeded = try await seed()
        try await seeded.actor.removeWorkoutFromRouteGroup(workoutID: seeded.runA.id)
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let library = appState.workoutLibrary
        library.openSmartCollection(id: seeded.collection.id)
        #expect(library.routeFilter == .anyRoute)

        await appState.routeGroupsViewModel.removeWorkoutFromRouteGroup(workoutID: seeded.runB.id)
        manager.undo()
        await appState.libraryUndo.waitForSteps()

        #expect(appState.routeGroupsViewModel.routeGroups.map(\.id) == [seeded.groupB.id])
        #expect(library.routeFilter == .anyRoute)
    }

    /// A merge and its undo change the route of the open collection, not the
    /// user. The search field then writes its text again, which must not make
    /// the collection look edited.
    @Test func testAMergeAndItsUndoKeepTheOpenCollectionUnmodified() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let library = appState.workoutLibrary
        let unmodified = WorkoutLibraryQueryContext.smartCollection(id: seeded.collection.id, isModified: false)
        library.openSmartCollection(id: seeded.collection.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)
        library.searchText = String(library.searchText)
        #expect(library.routeFilter == .group(seeded.groupB.id))
        #expect(library.queryContext == unmodified)

        manager.undo()
        await appState.libraryUndo.waitForSteps()
        library.searchText = String(library.searchText)
        #expect(library.routeFilter == .group(seeded.groupA.id))
        #expect(library.queryContext == unmodified)
    }

    /// Removing the last run deletes the route. Undo brings it back.
    @Test func testRemovingTheLastRunIsUndoneAndRedone() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)
        let routes = appState.routeGroupsViewModel
        routes.refreshRouteGroups()
        routes.selectedGroupID = seeded.groupA.id
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)
        appState.personalHeatmap.routeFilter = .group(seeded.groupA.id)
        let before = try saved()

        await routes.removeWorkoutFromRouteGroup(workoutID: seeded.runA.id)
        #expect(routes.rows.map(\.id) == [seeded.groupB.id])
        #expect(appState.workoutLibrary.routeFilter == .anyRoute)

        manager.undo()
        await appState.libraryUndo.waitForSteps()
        #expect(try saved() == before)
        #expect(routes.selectedGroupID == seeded.groupA.id)
        #expect(appState.workoutLibrary.routeFilter == .group(seeded.groupA.id))
        #expect(appState.personalHeatmap.routeFilter == .group(seeded.groupA.id))

        manager.redo()
        await appState.libraryUndo.waitForSteps()
        #expect(routes.rows.map(\.id) == [seeded.groupB.id])
    }

    /// The errors of the Routes workspace once went to a sheet on another page.
    @Test func testAFailedMergeShowsAnErrorAndRecordsNothing() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let manager = undoManager(for: appState)

        await appState.routeGroupsViewModel.mergeRouteGroups(sourceID: UUID(), into: seeded.groupB.id)

        #expect(appState.showingError)
        #expect(!manager.canUndo)
    }
}
