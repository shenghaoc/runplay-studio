import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Routes workspace navigation and the Routes view-model derivation.
@Suite struct RouteGroupsWorkspaceTests {
    @Test func testTheReclusterSummaryCountsOnlyTheRunsOnARoute() {
        let route = UUID()
        let summary = RouteGroupsViewModel.reclusterSummary(groupCount: 1, assignments: [
            WorkoutRouteGroupAssignment(workoutID: UUID(), groupID: route),
            WorkoutRouteGroupAssignment(workoutID: UUID(), groupID: route),
            WorkoutRouteGroupAssignment(workoutID: UUID(), groupID: nil)
        ])
        #expect(summary == "2 runs on 1 route")
    }

    @Test(arguments: [(days: 0, marks: 1), (3, 4), (40, 3), (800, 3)])
    func testTheProgressionAxisMarksDistinctDays(days: Int, marks: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let first = Date(timeIntervalSince1970: 1_790_000_000)
        let last = first.addingTimeInterval(Double(days) * 86_400)
        let dates = RouteProgressionAxis.markDates(for: [last, first], calendar: calendar)
        #expect(dates.count == marks)
        #expect(Set(dates).count == dates.count)
        #expect(dates.allSatisfy { $0 == calendar.startOfDay(for: $0) && $0 <= last })
    }


    // MARK: - Navigation

    @Test func testShowRouteGroupsSetsWorkspaceAndSidebarSelection() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.navigation.showRouteGroups()

        #expect(appState.workspaceMode == .routeGroups)
        #expect(appState.navigation.sidebarSelection == .routeGroups)
        appState.navigation.applySidebarSelection(.routeGroups)
        #expect(appState.workspaceMode == .routeGroups)
    }

    @Test func testWorkspaceCommandOpensRoutes() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.navigation.handleWorkspaceCommand(.showRouteGroups)
        #expect(appState.workspaceMode == .routeGroups)
    }

    // MARK: - View-model derivation

    private func groupedOrganization(for runs: [RunWorkout]) -> WorkoutLibraryOrganizationSnapshot {
        let group = WorkoutRouteGroup(
            id: UUID(),
            name: "Park Loop",
            representativeSummary: WorkoutRouteGroupSummary(
                workoutID: runs[0].id,
                startDate: runs[0].metadata.startDate,
                facts: RouteGroupingRouteFacts(workout: runs[0])
            )
        )
        let assignments = runs.map {
            WorkoutRouteGroupAssignment(workoutID: $0.id, groupID: group.id, )
        }
        return WorkoutLibraryOrganizationSnapshot(
            routeGroups: [group],
            routeGroupAssignments: assignments
        )
    }

    @Test func testViewModelDerivesRowsStatsAndProgression() {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(workouts: runs.summaries, organization: groupedOrganization(for: runs))

        #expect(viewModel.rows.count == 1)
        let row = viewModel.rows[0]
        #expect(row.displayName == "Park Loop")
        #expect(row.runCount == 3)
        #expect(row.bestPaceSecondsPerKilometer == 300)
        #expect(row.medianPaceSecondsPerKilometer == 300)
        #expect(row.latestPaceSecondsPerKilometer == 300)
        #expect(viewModel.pendingAssignmentCount == 0)

        viewModel.selectedGroupID = viewModel.rows[0].id
        #expect(viewModel.memberRows.count == 3)
        #expect(viewModel.progressionPoints.count == 3)
        #expect(viewModel.representativeWorkoutID == runs[0].id)
        // Members sort newest first; chart points ascend by date.
        #expect(
            viewModel.memberRows[0].date! >= viewModel.memberRows[2].date!
        )
        #expect(
            viewModel.progressionPoints[0].date <= viewModel.progressionPoints[2].date
        )
        #expect(!viewModel.memberRows[0].isReversed)
    }

    @Test func testOnlyTheReversedRunIsMarkedReversed() async throws {
        let runs = [
            RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: 0),
            RouteGroupsWorkspaceFixtures.reversedLoopRepeat(sideMeters: 1_250, index: 1),
            RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: 2),
        ]
        let details = WorkoutDetailLoader(store: nil)
        details.keepUnsaved(runs)
        let viewModel = RouteGroupsViewModel(workoutDetails: details)
        viewModel.refresh(workouts: runs.summaries, organization: groupedOrganization(for: runs))
        viewModel.selectedGroupID = try #require(viewModel.rows.first?.id)
        await viewModel.reversalTask?.value

        #expect(viewModel.reversalFlags == [runs[0].id: false, runs[1].id: true, runs[2].id: false])
        #expect(viewModel.memberRows.filter(\.isReversed).map(\.id) == [runs[1].id])
    }

    /// The first group's check has found its reversed run and waits for the
    /// next one when the user opens the second group.
    @Test func testSwitchingGroupsDuringTheCheckDropsTheOldFlags() async throws {
        let old = [
            RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: 0),
            RouteGroupsWorkspaceFixtures.reversedLoopRepeat(sideMeters: 1_250, index: 1),
            RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: 2),
        ]
        let new = [
            RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 600, index: 3),
            RouteGroupsWorkspaceFixtures.reversedLoopRepeat(sideMeters: 600, index: 4),
        ]
        let source = OneHeldWorkoutSource(old + new, held: old[2].id)
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: source))
        let oldGroup = groupedOrganization(for: old)
        let newGroup = groupedOrganization(for: new)
        viewModel.refresh(workouts: (old + new).summaries, organization: WorkoutLibraryOrganizationSnapshot(
            routeGroups: oldGroup.routeGroups + newGroup.routeGroups,
            routeGroupAssignments: oldGroup.routeGroupAssignments + newGroup.routeGroupAssignments
        ))

        viewModel.selectedGroupID = oldGroup.routeGroups[0].id
        let oldCheck = try #require(viewModel.reversalTask)
        await source.waitUntilHeld()
        viewModel.selectedGroupID = newGroup.routeGroups[0].id
        await viewModel.reversalTask?.value
        source.release()
        await oldCheck.value

        #expect(viewModel.reversalFlags == [new[0].id: false, new[1].id: true])
        #expect(viewModel.memberRows.filter(\.isReversed).map(\.id) == [new[1].id])
    }

    @Test func testViewModelCountsPendingAssignments() {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        // No organization at all: every workout is pending (nil marker).
        viewModel.refresh(workouts: runs.summaries, organization: .empty)
        #expect(viewModel.pendingAssignmentCount == 3)
        #expect(viewModel.rows.count == 0)
    }

    /// Re-cluster surfaces the unreadable-workout error with its count and
    /// never shows the completion summary for that failed pass.
    @Test func testReclusterFailureShowsErrorWithCountInsteadOfCompletionSummary() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RouteGroupsReclusterErrorTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SwiftDataWorkoutLibraryStore(rootURL: root)
        let runs = (0..<2).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        try store.save(WorkoutLibraryState(
            workoutIDs: runs.map(\.id),
            selectedWorkoutID: runs[0].id
        ), writing: runs)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        try store.damageData(of: runs[0].id)

        let routes = appState.routeGroupsViewModel
        routes.reclusterRouteGroups()
        await routes.routeGroupReclusterTask?.value

        let message = try #require(appState.errorMessage)
        #expect(message.contains("1"), "error must include the failed workout count: \(message)")
        #expect(message.localizedCaseInsensitiveContains("could not be read"), Comment(rawValue: message))
        #expect(routes.lastReclusterSummary == nil, "a failed pass must not report completion")
    }

    // MARK: - Derived-name adoption

    /// Two unrelated groups whose geometry rounds to the same base name must
    /// not render identically in the routes list: the rows read the
    /// set-level derived names, so colliding siblings disambiguate.
    @Test func testCollidingGroupsGetDistinctDerivedRowNames() {
        let north = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 3, totalDistanceMeters: 5_000
        )
        let east = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 93, totalDistanceMeters: 5_000
        )
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(
            workouts: [],
            organization: RouteGroupsWorkspaceFixtures.organization(groups: [north, east])
        )

        #expect(viewModel.rows.count == 2)
        let names = Set(viewModel.rows.map(\.displayName))
        #expect(names.count == 2, "colliding groups must be tellable apart: \(names)")
        for name in names {
            #expect(name.hasPrefix("5.0 km Loop ("), "got \(name)")
        }
    }

    /// A group with no persisted representative summary falls back to the
    /// plain unnamed string rather than inventing geometry.
    @Test func testSummarylessGroupFallsBackToUnnamed() {
        let empty = WorkoutRouteGroup(id: UUID(), name: nil, representativeSummary: nil)
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(
            workouts: [],
            organization: RouteGroupsWorkspaceFixtures.organization(groups: [empty])
        )

        #expect(viewModel.rows.first?.displayName == "Route")
    }

    /// All three surfaces read the same set-level derivation, so one group
    /// must carry one name everywhere. Deriving per row, or over the menus'
    /// `prefix(15)` window instead of the full set, breaks this.
    ///
    /// Core's `RouteGroupingTests` prove that the names are pairwise distinct.
    @Test func testMenuNamesMatchRowNamesForTheSameGroupSet() {
        // Twenty-one colliding groups: more than the menus' 15-row cap, so a
        // window-scoped derivation would name the visible ones differently.
        let groups = (0..<21).map { index in
            RouteGroupsWorkspaceFixtures.namingGroup(
                bearingDegrees: Double(index) * 17,
                totalDistanceMeters: 5_000,
                date: RouteGroupsWorkspaceFixtures.epoch.addingTimeInterval(Double(index) * 86_400)
            )
        }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(
            workouts: [],
            organization: RouteGroupsWorkspaceFixtures.organization(groups: groups)
        )

        let rowNames = Dictionary(
            uniqueKeysWithValues: viewModel.rows.map { ($0.id, $0.displayName) }
        )
        #expect(rowNames.count == groups.count, "every group must produce a row")

        let names = WorkoutRouteGroup.derivedDisplayNames(
            for: groups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
        for group in groups {
            let expected = rowNames[group.id]
            #expect(expected != nil)
            #expect(
                WorkoutLibraryView.routeFilterMenuName(for: group, derivedNames: names) == expected,
                "library filter menu disagrees with the routes list"
            )
            #expect(
                PersonalHeatmapView.heatmapRouteMenuName(for: group, derivedNames: names) == expected,
                "heatmap picker disagrees with the routes list"
            )
        }

        // Collision-awareness is genuinely engaged: the bare base name alone
        // would be shared by all 21, so most rows must carry a discriminator.
        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        let disambiguated = rowNames.values.filter { $0 != base }.count
        #expect(
            disambiguated > 15,
            "expected most of the 21 colliding groups to be disambiguated, got \(disambiguated)"
        )
    }

    /// The loop-closure threshold has exactly one product copy, in Core, so the
    /// routes list must name its rows with Core's 100 m: a finish 90 m from the
    /// start closes a loop, and one 110 m away does not.
    @Test func testRepresentativeLoopClosureUsesTheCoreThreshold() {
        #expect(
            WorkoutRouteGroup.defaultLoopClosureDistanceMeters == 100,
            "the product loop-closure threshold changed; update this expectation deliberately"
        )
        let inside = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 3, totalDistanceMeters: 5_000, finishNorthMeters: 90
        )
        let outside = RouteGroupsWorkspaceFixtures.namingGroup(
            bearingDegrees: 3, totalDistanceMeters: 5_000, finishNorthMeters: 110
        )
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(
            workouts: [],
            organization: RouteGroupsWorkspaceFixtures.organization(groups: [inside, outside])
        )

        let names = Dictionary(uniqueKeysWithValues: viewModel.rows.map { ($0.id, $0.displayName) })
        #expect(names[inside.id] == "5.0 km Loop")
        #expect(names[outside.id] == "5.0 km Route")
    }

    // MARK: - Heatmap picker follows the assignment pass

    /// The Personal Heatmap route picker reads its groups from the heatmap
    /// view model, which learns about organization changes only through
    /// `applyOrganization`. The post-import assignment pass (and a full
    /// re-cluster) publish their result through `applyRouteGroupPassResult`,
    /// so a group created in this session must reach the picker without a
    /// relaunch.
    @Test func testAssignmentPassResultReachesTheHeatmapPicker() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let group = RouteGroupsWorkspaceFixtures.namingGroup(bearingDegrees: 45, totalDistanceMeters: 1_200)
        let workoutID = UUID()

        appState.routeGroupsViewModel.applyRouteGroupPassResult(
            groups: [group],
            assignments: [
                WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: group.id)
            ]
        )

        #expect(
            appState.personalHeatmap.routeGroups.map(\.id) == [group.id],
            "the heatmap picker must offer a group the assignment pass just created"
        )
        #expect(
            appState.workoutLibrary.routeGroups.map(\.id) == [group.id],
            "the library filter already follows the pass; the two pickers must agree"
        )
    }

    // MARK: - Layout budget

    /// The Routes split panes plus the navigation sidebar have to fit inside
    /// the declared minimum window width. Panes that sum to the whole window
    /// minimum leave nothing for the sidebar: at 720x500 the detail pane is
    /// squeezed below its own minimum, and the Latest Pace value and the
    /// Rename button are clipped off-window.
    @Test func testRoutesSplitMinimumsFitTheMinimumWindowAlongsideTheSidebar() {
        let panes = AppDesign.WindowLayout.routeListMinWidth
            + AppDesign.WindowLayout.routeDetailMinWidth

        #expect(
            panes <= AppDesign.WindowLayout.workspaceWidthBudget,
            """
            Routes split minimums (\(panes)pt) exceed the workspace budget \
            (\(AppDesign.WindowLayout.workspaceWidthBudget)pt = \
            \(AppDesign.WindowLayout.minimumContentWidth)pt window minus \
            \(AppDesign.WindowLayout.sidebarAllowance)pt sidebar).
            """
        )
    }

    /// The budget must not be met by shrinking a pane below usability.
    @Test func testRoutesSplitMinimumsStayUsable() {
        #expect(AppDesign.WindowLayout.routeListMinWidth >= 160)
        #expect(AppDesign.WindowLayout.routeDetailMinWidth >= 280)
    }
}

/// Saved workouts, one of which is not handed over until `release()`, also
/// when its reader is cancelled.
@MainActor
private final class OneHeldWorkoutSource: WorkoutLoading {
    private let workouts: [UUID: RunWorkout]
    private let heldID: UUID
    private let held = AsyncStream<Void>.makeStream()
    private var reader: CheckedContinuation<Void, Never>?

    init(_ workouts: [RunWorkout], held: UUID) {
        self.workouts = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
        heldID = held
    }

    func waitUntilHeld() async {
        var iterator = held.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func release() {
        reader?.resume()
        reader = nil
    }

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        if id == heldID {
            await withCheckedContinuation { continuation in
                reader = continuation
                held.continuation.yield()
            }
        }
        guard let workout = workouts[id] else { throw WorkoutLibraryError.workoutMissing(id) }
        return workout
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        throw WorkoutLibraryError.libraryUnreadable("Not used here")
    }
}
