import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// Each application error stays until the user has dismissed it.
@Suite struct AppErrorQueueTests {
    private func makeAppState() -> AppState {
        AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
    }

    @Test func testErrorsAreShownOldestFirst() {
        let appState = makeAppState()
        appState.presentError("First")
        appState.presentError("Second")
        #expect(appState.errorMessage == "First")

        appState.showingError = false
        #expect(appState.isModalPresentationActive)
        appState.showNextError()
        #expect(appState.showingError)
        #expect(appState.errorMessage == "Second")

        appState.showingError = false
        appState.showNextError()
        #expect(!appState.showingError)
        #expect(appState.errorMessage == nil)
        #expect(!appState.isModalPresentationActive)
    }

    /// SwiftUI shows an empty alert when it opens one while another closes.
    @Test func testAnErrorDuringTheClosingOfAnAlertWaits() {
        let appState = makeAppState()
        appState.presentError("First")
        appState.showingError = false
        appState.presentError("Second")
        #expect(!appState.showingError)

        appState.showNextError()
        #expect(appState.showingError)
        #expect(appState.errorMessage == "Second")
    }

    @Test func testAMessageIsNotShownTwice() {
        let appState = makeAppState()
        for message in ["First", "Second", "First", "Second"] { appState.presentError(message) }
        #expect(appState.errors.map(\.message) == ["First", "Second"])

        // Once dismissed, the same problem can be reported again.
        appState.showingError = false
        appState.presentError("First")
        #expect(appState.errors.map(\.message) == ["Second", "First"])
    }

    /// The alert is about another error, but the last session's run is still kept.
    @Test func testAFailedRunWaitingBehindAnotherErrorIsStillRemembered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppErrorQueueTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SwiftDataWorkoutLibraryStore(rootURL: root)
        let runs = [RunWorkout(source: .gpx), RunWorkout(source: .gpx)]
        try store.save(WorkoutLibraryState(workoutIDs: runs.map(\.id), selectedWorkoutID: runs[0].id), writing: runs)
        try store.damageData(of: runs[1].id)
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        await appState.start()
        appState.presentError("Another error")

        await appState.restoreSelectedWorkoutFromStorage(runs[1].id.uuidString)

        #expect(appState.errors.count == 2)
        #expect(appState.failedOpeningWorkoutID == nil)
        #expect(appState.workoutIDToRemember == runs[1].id)
    }
}
