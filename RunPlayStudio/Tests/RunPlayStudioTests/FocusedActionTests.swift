import XCTest
import RunPlayCore
@testable import RunPlayStudio

@MainActor
final class FocusedActionTests: XCTestCase {

    func testReplayActionsAreUnavailableByDefault() {
        let actions = ReplayActions()
        XCTAssertFalse(actions.isAvailable())
        // The default actions are callable and do nothing.
        actions.togglePlayPause()
        actions.seekBackward()
        actions.seekForward()
        actions.stepBackward()
        actions.stepForward()
        actions.slower()
        actions.faster()
        actions.restart()
    }

    /// The controller calls the replay commands make, in one sequence. The
    /// commands themselves are wired in `WorkoutDetailView`.
    func testReplayCommandSequenceLeavesTheControllerStoppedAtTheStart() {
        let controller = ReplayController()
        controller.load(makeWorkout())

        controller.togglePlayPause()
        XCTAssertTrue(controller.isPlaying)
        controller.seekBySeconds(5)
        XCTAssertEqual(controller.state.currentTime, 5, accuracy: 0.01)
        controller.seekBySeconds(-5)
        controller.stepForward()
        XCTAssertEqual(controller.state.currentPointIndex, 1)
        controller.stepBackward()
        XCTAssertEqual(controller.state.currentPointIndex, 0)
        XCTAssertEqual(controller.faster(), 2.0)
        XCTAssertEqual(controller.slower(), 1.0)
        controller.restart()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.state.currentTime, 0, accuracy: 0.01)
    }

    func testLibraryActionsOfferNothingByDefault() {
        let actions = LibraryActions()
        XCTAssertFalse(actions.isAvailable())
        XCTAssertFalse(actions.canOpenSelection())
        XCTAssertFalse(actions.canEditTags())
    }

    func testMapActionsAreUnavailableByDefault() {
        let actions = MapActions()
        XCTAssertFalse(actions.isAvailable())
        XCTAssertTrue(actions.canTogglePresentation())
        XCTAssertEqual(actions.routeColorMode(), .solid)
    }

    func testMapActionsDoNotOfferRouteColorByDefault() {
        let actions = MapActions(isAvailable: { true })
        XCTAssertFalse(actions.supportsRouteColor())
        for mode in WorkoutRouteColorMode.allCases {
            XCTAssertFalse(actions.canSelectRouteColor(mode))
        }
    }

    func testRouteColorSelectabilityFollowsAvailability() {
        XCTAssertTrue(WorkoutRouteColorMode.solid.isSelectable(in: nil))
        for mode in WorkoutRouteColorMode.allCases where mode != .solid {
            XCTAssertFalse(mode.isSelectable(in: nil), "\(mode) before the probe runs")
        }

        let partial = RouteMetricModeAvailability(
            pace: true,
            heartRate: false,
            power: false,
            correctedElevation: true
        )
        XCTAssertTrue(WorkoutRouteColorMode.solid.isSelectable(in: partial))
        XCTAssertTrue(WorkoutRouteColorMode.pace.isSelectable(in: partial))
        XCTAssertFalse(WorkoutRouteColorMode.heartRate.isSelectable(in: partial))
        XCTAssertFalse(WorkoutRouteColorMode.power.isSelectable(in: partial))
        XCTAssertTrue(WorkoutRouteColorMode.correctedElevation.isSelectable(in: partial))

        let none = RouteMetricModeAvailability(
            solid: false,
            pace: false,
            heartRate: false,
            correctedElevation: false
        )
        XCTAssertTrue(WorkoutRouteColorMode.solid.isSelectable(in: none))
    }

    func testRouteColorMenuChecksOnlyTheSelectedMode() {
        for selected in WorkoutRouteColorMode.allCases {
            let checked = WorkoutRouteColorMode.allCases.filter { mode in
                mode.menuCheck(selectedMode: { selected }, select: { _ in }).wrappedValue
            }
            XCTAssertEqual(checked, [selected])
        }
    }

    func testChoosingAnUncheckedRouteColorRowSelectsItsMode() {
        var selected = WorkoutRouteColorMode.solid
        let elevation = WorkoutRouteColorMode.correctedElevation.menuCheck(
            selectedMode: { selected },
            select: { selected = $0 }
        )
        let solid = WorkoutRouteColorMode.solid.menuCheck(
            selectedMode: { selected },
            select: { selected = $0 }
        )
        XCTAssertFalse(elevation.wrappedValue)

        elevation.wrappedValue = true

        XCTAssertEqual(selected, .correctedElevation)
        XCTAssertTrue(elevation.wrappedValue)
        XCTAssertFalse(solid.wrappedValue, "the check mark moves off the old mode")
    }

    func testChoosingTheCheckedRouteColorRowKeepsTheSelection() {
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

        XCTAssertEqual(selections, [])
        XCTAssertEqual(selected, .pace)
        XCTAssertTrue(pace.wrappedValue)
    }

    func testExportCommandRelayDeliversEachRequestOnce() {
        let relay = ExportCommandRelay()
        let actions = relay.actions(for: makeWorkout())

        XCTAssertNil(relay.takePendingCommand())
        actions.exportSummaryCardPNG()
        XCTAssertEqual(relay.pendingCommand, .summaryCardPNG)
        XCTAssertEqual(relay.takePendingCommand(), .summaryCardPNG)
        XCTAssertNil(relay.pendingCommand)

        // Repeating the same export must post a fresh request.
        actions.exportSummaryCardPNG()
        XCTAssertEqual(relay.takePendingCommand(), .summaryCardPNG)

        actions.exportAllCSV()
        XCTAssertEqual(relay.takePendingCommand(), .allCSV)
    }

    func testExportCommandRelayGatesOptionalExports() {
        let relay = ExportCommandRelay()
        let actions = relay.actions(for: makeWorkout())

        XCTAssertFalse(actions.canExportRouteReplay())
        relay.canExportRouteReplay = true
        XCTAssertTrue(actions.canExportRouteReplay())
        XCTAssertFalse(actions.canExportRecordedLaps(), "fixture has no recorded laps")
    }

    func testCommandBlockingPreferenceReducesAcrossPresentationHosts() {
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
        XCTAssertTrue(isBlocked)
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
