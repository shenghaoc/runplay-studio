import Foundation
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct FocusedActionTests {

    @Test(arguments: WorkoutRouteColorMode.allCases)
    func testMapActionsDoNotOfferRouteColorByDefault(mode: WorkoutRouteColorMode) {
        let actions = MapActions(isAvailable: { true })
        #expect(!actions.supportsRouteColor())
        #expect(!actions.canSelectRouteColor(mode))
    }

    @Test func testRouteColorSelectabilityFollowsAvailability() {
        #expect(WorkoutRouteColorMode.solid.isSelectable(in: nil))
        for mode in WorkoutRouteColorMode.allCases where mode != .solid {
            #expect(!mode.isSelectable(in: nil), "\(mode) before the probe runs")
        }

        let partial = RouteMetricModeAvailability(
            pace: true,
            heartRate: false,
            power: false,
            correctedElevation: true
        )
        #expect(WorkoutRouteColorMode.solid.isSelectable(in: partial))
        #expect(WorkoutRouteColorMode.pace.isSelectable(in: partial))
        #expect(!WorkoutRouteColorMode.heartRate.isSelectable(in: partial))
        #expect(!WorkoutRouteColorMode.power.isSelectable(in: partial))
        #expect(WorkoutRouteColorMode.correctedElevation.isSelectable(in: partial))

        let none = RouteMetricModeAvailability(
            solid: false,
            pace: false,
            heartRate: false,
            correctedElevation: false
        )
        #expect(WorkoutRouteColorMode.solid.isSelectable(in: none))
    }

    @Test(arguments: WorkoutRouteColorMode.allCases)
    func testRouteColorMenuChecksOnlyTheSelectedMode(selected: WorkoutRouteColorMode) {
        let checked = WorkoutRouteColorMode.allCases.filter { mode in
            mode.menuCheck(selectedMode: { selected }, select: { _ in }).wrappedValue
        }
        #expect(checked == [selected])
    }

    @Test func testChoosingAnUncheckedRouteColorRowSelectsItsMode() {
        var selected = WorkoutRouteColorMode.solid
        let elevation = WorkoutRouteColorMode.correctedElevation.menuCheck(
            selectedMode: { selected },
            select: { selected = $0 }
        )
        let solid = WorkoutRouteColorMode.solid.menuCheck(
            selectedMode: { selected },
            select: { selected = $0 }
        )
        #expect(!elevation.wrappedValue)

        elevation.wrappedValue = true

        #expect(selected == .correctedElevation)
        #expect(elevation.wrappedValue)
        #expect(!solid.wrappedValue, "the check mark moves off the old mode")
    }

    @Test func testChoosingTheCheckedRouteColorRowKeepsTheSelection() {
        // A menu sends `false` when its checked Toggle row is chosen again.
        var selected = WorkoutRouteColorMode.pace
        var selections: [WorkoutRouteColorMode] = []
        let pace = WorkoutRouteColorMode.pace.menuCheck(
            selectedMode: { selected },
            select: {
                selections.append($0)
                selected = $0
            }
        )

        pace.wrappedValue = false

        #expect(selections == [])
        #expect(selected == .pace)
        #expect(pace.wrappedValue)
    }

    @Test func testExportCommandRelayDeliversEachRequestOnce() {
        let relay = ExportCommandRelay()
        let actions = relay.actions(for: makeWorkout())

        #expect(relay.takePendingCommand() == nil)
        actions.exportSummaryCardPNG()
        #expect(relay.pendingCommand == .summaryCardPNG)
        #expect(relay.takePendingCommand() == .summaryCardPNG)
        #expect(relay.pendingCommand == nil)

        // Repeating the same export must post a fresh request.
        actions.exportSummaryCardPNG()
        #expect(relay.takePendingCommand() == .summaryCardPNG)

        actions.exportAllCSV()
        #expect(relay.takePendingCommand() == .allCSV)
    }

    @Test func testExportCommandRelayGatesOptionalExports() {
        let relay = ExportCommandRelay()
        let actions = relay.actions(for: makeWorkout())

        #expect(!actions.canExportRouteReplay())
        relay.canExportRouteReplay = true
        #expect(actions.canExportRouteReplay())
        #expect(!actions.canExportRecordedLaps(), "fixture has no recorded laps")
    }

    @Test func testCommandBlockingPreferenceReducesAcrossPresentationHosts() {
        var isBlocked = false
        CommandBlockingPresentationPreferenceKey.reduce(
            value: &isBlocked,
            nextValue: { false }
        )
        CommandBlockingPresentationPreferenceKey.reduce(
            value: &isBlocked,
            nextValue: { true }
        )
        CommandBlockingPresentationPreferenceKey.reduce(
            value: &isBlocked,
            nextValue: { false }
        )
        #expect(isBlocked)
    }

    private func makeWorkout() -> RunWorkout {
        let points = (0..<20).map { i -> RoutePoint in
            let fraction = Double(i) / 19.0
            return RoutePoint(
                timestamp: Date().addingTimeInterval(fraction * 400),
                latitude: 37.7749 + fraction * 0.01,
                longitude: -122.4194 + fraction * 0.01,
                altitudeMeters: 10,
                distanceFromStartMeters: fraction * 2000,
                elapsedSeconds: fraction * 400
            )
        }
        return RunWorkout(routePoints: points)
    }
}
