import XCTest
@testable import RunPlayCore
@testable import RunPlayStudio

/// Routes workspace navigation, session restoration (v5), and the Routes
/// view-model derivation.
@MainActor
final class RouteGroupsWorkspaceTests: XCTestCase {

    // MARK: - Navigation

    func testShowRouteGroupsSetsWorkspaceAndSidebarSelection() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.navigation.showRouteGroups()

        XCTAssertEqual(appState.workspaceMode, .routeGroups)
        XCTAssertEqual(appState.navigation.sidebarSelection, .routeGroups)
        appState.navigation.applySidebarSelection(.routeGroups)
        XCTAssertEqual(appState.workspaceMode, .routeGroups)
    }

    func testWorkspaceCommandOpensRoutes() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.navigation.handleWorkspaceCommand(.showRouteGroups)
        XCTAssertEqual(appState.workspaceMode, .routeGroups)
    }

    // MARK: - Session

    func testSessionDestinationRouteGroupsRoundTrips() throws {
        let snapshot = AppSessionSnapshot(destination: .routeGroups)

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(AppSessionSnapshot.self, from: data)
        XCTAssertEqual(decoded.destination, .routeGroups)
    }

    func testApplySessionSnapshotRestoresRoutesWorkspace() async {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await appState.applySessionSnapshot(AppSessionSnapshot(destination: .routeGroups))
        XCTAssertEqual(appState.workspaceMode, .routeGroups)
    }

    func testMakeSessionSnapshotCapturesRoutesDestination() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        appState.navigation.showRouteGroups()
        let snapshot = appState.makeSessionSnapshot()
        XCTAssertEqual(snapshot.destination, .routeGroups)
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

    func testViewModelDerivesRowsStatsAndProgression() {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(workouts: runs.summaries, organization: groupedOrganization(for: runs))

        XCTAssertEqual(viewModel.rows.count, 1)
        let row = viewModel.rows[0]
        XCTAssertEqual(row.displayName, "Park Loop")
        XCTAssertEqual(row.runCount, 3)
        XCTAssertEqual(row.bestPaceSecondsPerKilometer, 300)
        XCTAssertEqual(row.medianPaceSecondsPerKilometer, 300)
        XCTAssertEqual(row.latestPaceSecondsPerKilometer, 300)
        XCTAssertEqual(viewModel.pendingAssignmentCount, 0)

        viewModel.selectedGroupID = viewModel.rows[0].id
        XCTAssertEqual(viewModel.memberRows.count, 3)
        XCTAssertEqual(viewModel.progressionPoints.count, 3)
        XCTAssertEqual(viewModel.representativeWorkoutID, runs[0].id)
        // Members sort newest first; chart points ascend by date.
        XCTAssertGreaterThanOrEqual(
            viewModel.memberRows[0].date!,
            viewModel.memberRows[2].date!
        )
        XCTAssertLessThanOrEqual(
            viewModel.progressionPoints[0].date,
            viewModel.progressionPoints[2].date
        )
        XCTAssertFalse(viewModel.memberRows[0].isReversed)
    }

    func testViewModelCountsPendingAssignments() {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        // No organization at all: every workout is pending (nil marker).
        viewModel.refresh(workouts: runs.summaries, organization: .empty)
        XCTAssertEqual(viewModel.pendingAssignmentCount, 3)
        XCTAssertEqual(viewModel.rows.count, 0)
    }

    /// Re-cluster surfaces the unreadable-workout error with its count and
    /// never shows the completion summary for that failed pass.
    func testReclusterFailureShowsErrorWithCountInsteadOfCompletionSummary() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RouteGroupsReclusterErrorTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileWorkoutLibraryStore(rootURL: root)
        let runs = (0..<2).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        for run in runs {
            try store.saveWorkout(run)
        }
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: runs.map(\.id),
            selectedWorkoutID: runs[0].id
        ))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        let unreadable = root
            .appendingPathComponent("workouts")
            .appendingPathComponent("\(runs[0].id.uuidString).json")
        try Data("not a workout".utf8).write(to: unreadable, options: .atomic)

        let routes = appState.routeGroupsViewModel
        routes.reclusterRouteGroups()
        for _ in 0..<500 where appState.errorMessage == nil || routes.isRouteGroupPassRunning {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let message = try XCTUnwrap(appState.errorMessage)
        XCTAssertTrue(message.contains("1"), "error must include the failed workout count: \(message)")
        XCTAssertTrue(message.localizedCaseInsensitiveContains("could not be read"), message)
        XCTAssertNil(routes.lastReclusterSummary, "a failed pass must not report completion")
    }

    // MARK: - Derived-name adoption (#134 part 1)

    /// Two unrelated groups whose geometry rounds to the same base name must
    /// not render identically in the routes list: the rows now read the
    /// set-level derived names, so colliding siblings disambiguate.
    func testCollidingGroupsGetDistinctDerivedRowNames() {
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

        XCTAssertEqual(viewModel.rows.count, 2)
        let names = Set(viewModel.rows.map(\.displayName))
        XCTAssertEqual(names.count, 2, "colliding groups must be tellable apart: \(names)")
        for name in names {
            XCTAssertTrue(name.hasPrefix("5.0 km Loop ("), "got \(name)")
        }
    }

    /// A group with no persisted representative summary falls back to the
    /// plain unnamed string rather than inventing geometry.
    func testSummarylessGroupFallsBackToUnnamed() {
        let empty = WorkoutRouteGroup(id: UUID(), name: nil, representativeSummary: nil)
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        viewModel.refresh(
            workouts: [],
            organization: RouteGroupsWorkspaceFixtures.organization(groups: [empty])
        )

        XCTAssertEqual(viewModel.rows.first?.displayName, "Route")
    }

    /// All three surfaces read the same set-level derivation, so one group
    /// must carry one name everywhere. Deriving per row, or over the menus'
    /// `prefix(15)` window instead of the full set, breaks this.
    ///
    /// This test does **not** assert that the 21 names are pairwise distinct:
    /// a straddling fine sector can defeat Core's digest escalation, so that
    /// invariant currently fails and is tracked as issue #158 rather than
    /// being papered over here. What #149 owns is that every surface agrees.
    func testMenuNamesMatchRowNamesForTheSameGroupSet() {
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
        XCTAssertEqual(rowNames.count, groups.count, "every group must produce a row")

        let names = WorkoutRouteGroup.derivedDisplayNames(
            for: groups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
        for group in groups {
            let expected = rowNames[group.id]
            XCTAssertNotNil(expected)
            XCTAssertEqual(
                WorkoutLibraryView.routeFilterMenuName(for: group, derivedNames: names),
                expected,
                "library filter menu disagrees with the routes list"
            )
            XCTAssertEqual(
                PersonalHeatmapView.heatmapRouteMenuName(for: group, derivedNames: names),
                expected,
                "heatmap picker disagrees with the routes list"
            )
        }

        // Collision-awareness is genuinely engaged: the bare base name alone
        // would be shared by all 21, so most rows must carry a discriminator.
        let base = WorkoutRouteGroup.defaultDisplayName(distanceMeters: 5_000, closesLoop: true)
        let disambiguated = rowNames.values.filter { $0 != base }.count
        XCTAssertGreaterThan(
            disambiguated,
            15,
            "expected most of the 21 colliding groups to be disambiguated, got \(disambiguated)"
        )
    }

    /// The loop-closure threshold has exactly one product copy: the Studio
    /// constant was removed in favour of Core's, so the routes list must name
    /// its rows with Core's 100 m: a finish 90 m from the start closes a
    /// loop, and one 110 m away does not.
    func testRepresentativeLoopClosureUsesTheCoreThreshold() {
        XCTAssertEqual(
            WorkoutRouteGroup.defaultLoopClosureDistanceMeters,
            100,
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
        XCTAssertEqual(names[inside.id], "5.0 km Loop")
        XCTAssertEqual(names[outside.id], "5.0 km Route")
    }

    // MARK: - Heatmap picker follows the assignment pass

    /// The Personal Heatmap route picker reads its groups from the heatmap
    /// view model, which learns about organization changes only through
    /// `applyOrganization`. The post-import assignment pass (and a full
    /// re-cluster) publish their result through `applyRouteGroupPassResult`,
    /// so a group created in this session must reach the picker without a
    /// relaunch — found by the #159 manual pass, where a fresh 317-run import
    /// left the picker at "Any Route" alone while the All Runs filter listed
    /// fifteen groups.
    func testAssignmentPassResultReachesTheHeatmapPicker() {
        let appState = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let group = RouteGroupsWorkspaceFixtures.namingGroup(bearingDegrees: 45, totalDistanceMeters: 1_200)
        let workoutID = UUID()

        appState.routeGroupsViewModel.applyRouteGroupPassResult(
            groups: [group],
            assignments: [
                WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: group.id)
            ]
        )

        XCTAssertEqual(
            appState.personalHeatmap.routeGroups.map(\.id),
            [group.id],
            "the heatmap picker must offer a group the assignment pass just created"
        )
        XCTAssertEqual(
            appState.workoutLibrary.routeGroups.map(\.id),
            [group.id],
            "the library filter already follows the pass; the two pickers must agree"
        )
    }

    // MARK: - Layout budget

    /// The Routes split panes plus the navigation sidebar have to fit inside
    /// the declared minimum window width. They previously summed to exactly
    /// the window minimum (300 + 420 = 720), leaving nothing for the sidebar,
    /// so at 720x500 the detail pane was squeezed below its own minimum and
    /// the Latest Pace column and the Rename button clipped off-window.
    func testRoutesSplitMinimumsFitTheMinimumWindowAlongsideTheSidebar() {
        let panes = AppDesign.WindowLayout.routeListMinWidth
            + AppDesign.WindowLayout.routeDetailMinWidth

        XCTAssertLessThanOrEqual(
            panes,
            AppDesign.WindowLayout.workspaceWidthBudget,
            """
            Routes split minimums (\(panes)pt) exceed the workspace budget \
            (\(AppDesign.WindowLayout.workspaceWidthBudget)pt = \
            \(AppDesign.WindowLayout.minimumContentWidth)pt window minus \
            \(AppDesign.WindowLayout.sidebarAllowance)pt sidebar).
            """
        )
    }

    /// The budget must not be met by shrinking a pane below usability.
    func testRoutesSplitMinimumsStayUsable() {
        XCTAssertGreaterThanOrEqual(AppDesign.WindowLayout.routeListMinWidth, 160)
        XCTAssertGreaterThanOrEqual(AppDesign.WindowLayout.routeDetailMinWidth, 280)
    }
}
