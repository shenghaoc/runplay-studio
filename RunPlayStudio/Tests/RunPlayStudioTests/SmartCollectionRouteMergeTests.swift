import Foundation
import RunPlayCore
import XCTest
@testable import RunPlayStudio

/// Opening or managing a saved collection after its route group was merged
/// keeps the rewritten filter.
@MainActor
final class SmartCollectionRouteMergeTests: XCTestCase {
    private var root: URL!
    private var store: FileWorkoutLibraryStore!

    private struct SeededLibrary {
        let actor: WorkoutLibraryStoreActor
        let runA: RunWorkout
        let runB: RunWorkout
        let groupA: WorkoutRouteGroup
        let groupB: WorkoutRouteGroup
        let collection: WorkoutSmartCollection
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmartCollectionRouteMergeTests-\(UUID())")
        store = FileWorkoutLibraryStore(rootURL: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(index: Int) -> RunWorkout {
        RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: index)
    }

    private func seed() async throws -> SeededLibrary {
        let runA = makeWorkout(index: 0)
        let runB = makeWorkout(index: 1)
        for workout in [runA, runB] {
            try store.saveWorkout(workout)
        }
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
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [runA.id, runB.id],
            routeGroups: [groupA, groupB],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: runA.id, groupID: groupA.id, algorithmVersion: 2),
                WorkoutRouteGroupAssignment(workoutID: runB.id, groupID: groupB.id, algorithmVersion: 2)
            ]
        ))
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

    func testOpeningACollectionAfterItsGroupMergeFiltersByTargetGroup() async throws {
        let seeded = try await seed()
        try await seeded.actor.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)

        let load = await seeded.actor.loadLibrary()
        guard case .workouts(let workouts, _, _, let organization, _) = load else {
            return XCTFail("Expected a loaded library, got \(load)")
        }
        let collection = try XCTUnwrap(organization.smartCollections.first)
        let viewModel = WorkoutLibraryViewModel(announcementPolicy: .silent())
        let querySignal = QueryCompletionSignal()
        viewModel.onQueryPublished = { querySignal.signal() }

        viewModel.replaceLibrary(
            workouts: workouts,
            favoriteIDs: [],
            organization: organization
        )
        let initialPublished = await querySignal.wait()
        XCTAssertTrue(initialPublished, "initial library query did not publish")
        viewModel.openSmartCollection(id: collection.id)
        let collectionPublished = await querySignal.wait()
        XCTAssertTrue(collectionPublished, "collection query did not publish")

        XCTAssertEqual(viewModel.routeFilter, .group(seeded.groupB.id))
        XCTAssertEqual(Set(viewModel.resultIDs), [seeded.runA.id, seeded.runB.id])
        XCTAssertFalse(viewModel.resultIDs.isEmpty)
    }

    /// A Studio merge refreshes the cached organization before the library
    /// view is handed the pre-merge collection snapshot. Opening that
    /// collection therefore filters by the surviving group without a reload.
    func testStudioMergeAdoptsTheRewrittenCollectionWithoutAReload() async throws {
        let seeded = try await seed()
        let appState = AppState(
            storeActor: seeded.actor,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        XCTAssertEqual(
            appState.libraryOrganization.smartCollections.first?.query.filter.route,
            .group(seeded.groupA.id)
        )

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        XCTAssertEqual(
            appState.libraryOrganization.smartCollections.first?.query.filter.route,
            .group(seeded.groupB.id)
        )
        XCTAssertEqual(
            appState.workoutLibrary.smartCollections.first?.query.filter.route,
            .group(seeded.groupB.id)
        )
        let collection = try XCTUnwrap(appState.libraryOrganization.smartCollections.first)
        appState.workoutLibrary.openSmartCollection(id: collection.id)
        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))
    }

    /// Renaming from a cached collection copy must keep the stored query: a
    /// merge has already rewritten its route filter, and sending the stale
    /// copy's query back would undo that redirect.
    func testRenamingACollectionFromAStaleCopyKeepsItsMergedRouteFilter() async throws {
        let seeded = try await seed()
        let appState = AppState(
            storeActor: seeded.actor,
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let staleCopy = try XCTUnwrap(appState.libraryOrganization.smartCollections.first)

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

        XCTAssertEqual(renamed?.name, "Renamed")
        XCTAssertEqual(renamed?.query.filter.route, .group(seeded.groupB.id))
        let load = await seeded.actor.loadLibrary()
        guard case .workouts(_, _, _, let organization, _) = load else {
            return XCTFail("Expected a loaded library, got \(load)")
        }
        let reloaded = try XCTUnwrap(organization.smartCollections.first)
        XCTAssertEqual(reloaded.name, "Renamed")
        XCTAssertEqual(reloaded.query.filter.route, .group(seeded.groupB.id))
    }

    func testMergeRedirectsLiveLibraryAndHeatmapRouteFilters() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)
        appState.personalHeatmap.routeFilter = .group(seeded.groupA.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))
        XCTAssertEqual(appState.personalHeatmap.routeFilter, .group(seeded.groupB.id))
    }

    func testRestoringSessionAfterMergeRedirectsSavedFiltersToTarget() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )
        let staleQuery = WorkoutLibrarySavedQuery(
            filter: WorkoutLibraryFilter(route: .group(seeded.groupA.id))
        )

        appState.workoutLibrary.restoreSessionState(
            manualQuery: staleQuery,
            activeSmartCollectionID: nil,
            activeSmartCollectionModified: false,
            modifiedWorkingQuery: nil
        )
        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))

        let collection = try XCTUnwrap(appState.workoutLibrary.smartCollections.first)
        appState.workoutLibrary.restoreSessionState(
            manualQuery: staleQuery,
            activeSmartCollectionID: collection.id,
            activeSmartCollectionModified: true,
            modifiedWorkingQuery: staleQuery
        )
        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))

        appState.personalHeatmap.restoreSessionState(
            AppSessionHeatmapState(routeGroupID: seeded.groupA.id)
        )
        XCTAssertEqual(appState.personalHeatmap.routeFilter, .group(seeded.groupB.id))
    }

    func testReturningToStashedManualQueryAfterMergeRedirectsToTarget() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let collection = try XCTUnwrap(appState.workoutLibrary.smartCollections.first)
        appState.workoutLibrary.routeFilter = .group(seeded.groupA.id)
        appState.workoutLibrary.openSmartCollection(id: collection.id)

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )
        appState.workoutLibrary.returnToManualQuery(clearSnapshot: true)

        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))
    }

    func testUpdatingModifiedCollectionAfterMergeKeepsTargetRouteFilter() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let collection = try XCTUnwrap(appState.workoutLibrary.smartCollections.first)
        appState.workoutLibrary.openSmartCollection(id: collection.id)
        appState.workoutLibrary.searchText = "Group"
        XCTAssertEqual(
            appState.workoutLibrary.queryContext,
            .smartCollection(id: collection.id, isModified: true)
        )

        await appState.routeGroupsViewModel.mergeRouteGroups(
            sourceID: seeded.groupA.id,
            into: seeded.groupB.id
        )

        XCTAssertEqual(appState.workoutLibrary.routeFilter, .group(seeded.groupB.id))
        let updated = await appState.libraryOrganization.updateActiveSmartCollectionFromCurrentQuery()
        XCTAssertNotNil(updated)
        let stored = try XCTUnwrap(try store.loadManifest().smartCollections.first)
        XCTAssertEqual(stored.query.filter.route, .group(seeded.groupB.id))
    }

    func testMergingSelectedRouteGroupSelectsTarget() async throws {
        let seeded = try await seed()
        let appState = await startedAppState(seeded)
        let routes = appState.routeGroupsViewModel
        routes.refresh(
            workouts: appState.workouts,
            organization: appState.currentOrganizationSnapshot()
        )
        routes.selectedGroupID = seeded.groupA.id
        XCTAssertEqual(routes.selectedGroupID, seeded.groupA.id)

        await routes.mergeRouteGroups(sourceID: seeded.groupA.id, into: seeded.groupB.id)

        XCTAssertEqual(routes.selectedGroupID, seeded.groupB.id)
    }

    func testQueryCompletionSignalWaitTimesOutAfterBoundedWait() async {
        let signal = QueryCompletionSignal()
        let signalled = await signal.wait(timeoutNanoseconds: 20_000_000)
        XCTAssertFalse(signalled)
    }
}

@MainActor
private final class QueryCompletionSignal {
    private var continuation: CheckedContinuation<Void, Never>?
    private var signalled = false
    private var timedOut = false

    func signal() {
        if let continuation {
            self.continuation = nil
            continuation.resume()
        } else {
            signalled = true
        }
    }

    func wait(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
        if signalled {
            signalled = false
            return true
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            guard !Task.isCancelled else { return }
            self.timedOut = true
            self.signal()
        }
        await withCheckedContinuation { continuation in
            if signalled {
                signalled = false
                continuation.resume()
                return
            }
            self.continuation = continuation
        }
        timeoutTask.cancel()
        if timedOut {
            timedOut = false
            return false
        }
        return true
    }
}
