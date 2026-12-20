import Foundation
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// The Personal Heatmap route menu's Any Route row, through the binding that
/// `PersonalHeatmapView` gives it: which states check it, and what choosing
/// it does.
@MainActor
@Suite struct PersonalHeatmapRouteMenuTests {
    private let group = RouteGroupsWorkspaceFixtures.namingGroup(bearingDegrees: 45, totalDistanceMeters: 1_200)

    private func makeViewModel() -> PersonalHeatmapViewModel {
        let vm = PersonalHeatmapViewModel(workoutDetails: WorkoutDetailLoader(store: nil), announcementPolicy: .silent())
        vm.applyOrganization(RouteGroupsWorkspaceFixtures.organization(groups: [group]))
        return vm
    }

    @Test func testAnyRouteIsCheckedOnlyWhileNoRouteIsChosen() {
        let vm = makeViewModel()
        let anyRoute = PersonalHeatmapView.anyRouteMenuCheck(for: vm)
        #expect(anyRoute.wrappedValue, "Any Route is the heatmap's default")

        vm.routeFilter = .group(group.id)
        #expect(!anyRoute.wrappedValue, "the chosen route's own row is checked instead")

        // The chosen route goes away, and the heatmap falls back to Any Route.
        vm.applyOrganization(RouteGroupsWorkspaceFixtures.organization(groups: []))
        #expect(vm.routeFilter == .anyRoute)
        #expect(anyRoute.wrappedValue)
    }

    @Test func testChoosingAnyRouteAppliesItEvenWhenChecked() {
        // The row's binding must apply its choice on every write: a menu sends
        // false when its checked Toggle row is chosen again. A spy records the
        // writes because assigning the same value does not notify Observation.
        var filter = WorkoutLibraryRouteFilter.group(group.id)
        var writes: [WorkoutLibraryRouteFilter] = []
        let row = WorkoutLibraryRouteMenuChoice.anyRoute.menuCheck(
            filter: { filter },
            setFilter: { filter = $0; writes.append($0) }
        )
        row.wrappedValue = true
        row.wrappedValue = false
        #expect(writes == [.anyRoute, .anyRoute], "every write applies Any Route")
        #expect(filter == .anyRoute)
        #expect(row.wrappedValue)

        // The heatmap's Any Route row reaches the view model for true and false.
        let vm = makeViewModel()
        vm.routeFilter = .group(group.id)
        let anyRoute = PersonalHeatmapView.anyRouteMenuCheck(for: vm)
        anyRoute.wrappedValue = true
        #expect(vm.routeFilter == .anyRoute)
        anyRoute.wrappedValue = false
        #expect(vm.routeFilter == .anyRoute)
        #expect(anyRoute.wrappedValue)
    }
}
