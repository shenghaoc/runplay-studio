import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Routes workspace navigation and the Routes view-model derivation.
@Suite struct RouteGroupsWorkspaceTests {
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
    }

    @Test func testViewModelCountsPendingAssignments() {
        let runs = (0..<3).map { RouteGroupsWorkspaceFixtures.loopRepeat(sideMeters: 1_250, index: $0) }
        let viewModel = RouteGroupsViewModel(workoutDetails: WorkoutDetailLoader(store: nil))
        // No organization at all: every workout is pending (nil marker).
        viewModel.refresh(workouts: runs.summaries, organization: .empty)
        #expect(viewModel.pendingAssignmentCount == 3)
        #expect(viewModel.rows.count == 0)
    }

    // MARK: - Derived-name adoption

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

    // MARK: - Heatmap picker follows the assignment pass

    /// The Personal Heatmap route picker reads its groups from the heatmap
    /// view model, which learns about organization changes only through
    /// `applyOrganization`. The post-import assignment pass publishes its
    /// result through `applyRouteGroupPassResult`,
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
