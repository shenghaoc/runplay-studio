import Accessibility
import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct AccessibilityAnnouncementTests {

    /// A failure interrupts what VoiceOver is saying; any other announcement
    /// waits, and can be skipped if a newer one starts first.
    @Test(arguments: [
        (AccessibilityAnnouncementEvent.importFailed(message: "bad zip"), AccessibilityAnnouncementPriority.default),
        (.exportFailed(message: "disk full"), .default),
        (.videoPreviewFailed(message: "no map"), .default),
        (.videoExportFailed(message: "disk full"), .default),
        (.importCompleted(name: "fixture.gpx"), .low),
        (.openedFilesImported(summary: "Imported 2 files.", hasFailures: false), .low),
        (.openedFilesImported(summary: "Could not import a.gpx.", hasFailures: true), .default),
        (.replayPaused, .low),
    ])
    func testOnlyFailuresInterruptSpeech(
        event: AccessibilityAnnouncementEvent,
        priority: AccessibilityAnnouncementPriority
    ) {
        #expect(event.priority == priority)
        let announcement = AccessibilityAnnouncer.announcement(for: event.message, priority: event.priority)
        #expect(String(announcement.characters) == event.message)
        #expect(announcement.accessibilitySpeechAnnouncementPriority == priority)
    }

    @Test func testDeliberateEventsProduceMessages() {
        let recorder = RecordingAccessibilityAnnouncer()
        let policy = AccessibilityAnnouncementPolicy(announcer: recorder)

        policy.handle(.replayPlayed)
        policy.handle(.replayPaused)
        policy.handle(.replayRestarted)
        policy.handle(.replayReachedEnd)
        policy.handle(.speedChanged(label: "2×"))
        policy.handle(.queryResultPublished(count: 3))
        policy.handle(.importCompleted(name: "fixture.gpx"))
        policy.handle(.heatmapReady(runCount: 5))

        #expect(recorder.messages.count == 8)
        #expect(recorder.messages[0] == "Replay playing.")
        #expect(recorder.messages[1] == "Replay paused.")
        #expect(recorder.messages.contains("3 runs."))
        #expect(recorder.messages.contains("Imported fixture.gpx."))
    }

    @Test func testQueryResultAnnouncesOncePerDistinctCount() {
        let recorder = RecordingAccessibilityAnnouncer()
        let policy = AccessibilityAnnouncementPolicy(announcer: recorder)

        policy.handle(.queryResultPublished(count: 2))
        policy.handle(.queryResultPublished(count: 2))
        policy.handle(.queryResultPublished(count: 0))
        policy.handle(.queryResultPublished(count: 0))

        #expect(recorder.messages == [
            "2 runs.",
            "No runs match the current search or filters."
        ])
    }

    @Test func testLibraryLoadSuppressesImmediateDuplicateQueryCount() {
        let recorder = RecordingAccessibilityAnnouncer()
        let policy = AccessibilityAnnouncementPolicy(announcer: recorder)

        policy.handle(.libraryLoaded(count: 2))
        policy.handle(.queryResultPublished(count: 2))
        policy.handle(.queryResultPublished(count: 1))

        #expect(recorder.messages == [
            "Library loaded. 2 runs.",
            "1 run.",
        ])
    }

    @Test func testAppStateComparisonTransitionsUseRetainedPolicy() {
        let recorder = RecordingAccessibilityAnnouncer()
        let appState = AppState(accessibilityAnnouncer: recorder)
        let primary = RunWorkout(metadata: WorkoutMetadata(name: "Primary"))
        let comparison = RunWorkout(metadata: WorkoutMetadata(name: "Comparison"))
        appState.showLibrary([primary, comparison])
        appState.selectedWorkout = primary

        appState.comparisonViewModel.setComparison(comparison)
        appState.comparisonViewModel.clearComparison()

        #expect(recorder.messages == [
            "Entered comparison.",
            "Ended comparison.",
        ])
    }

    @Test func testWorkoutLibraryPublishesQueryResultAnnouncement() async {
        let recorder = RecordingAccessibilityAnnouncer()
        let policy = AccessibilityAnnouncementPolicy(announcer: recorder)
        let viewModel = WorkoutLibraryViewModel(announcementPolicy: policy)
        let workout = RunWorkout(metadata: WorkoutMetadata(name: "Synthetic"))

        viewModel.replaceLibrary(workouts: [workout].summaries, favoriteIDs: [])
        await viewModel.queryTask?.value

        #expect(viewModel.resultIDs == [workout.id])
        #expect(recorder.messages.contains("1 run."))
    }

    @Test func testReplayTickAndProgressNeverAnnounce() {
        #expect(!AccessibilityAnnouncementPolicy.shouldAnnounceReplayTick())
        #expect(!AccessibilityAnnouncementPolicy.shouldAnnounceProgressPercent())
    }

    @Test func testEmptyMessageIsIgnored() {
        // The app's announcer, not the recording double: a blank message
        // returns before it is stored or posted.
        let announcer = AccessibilityAnnouncer()
        announcer.announce("   ", priority: .low)
        #expect(announcer.lastAnnouncement == nil)

        // The recording double follows the same rule, so the tests that use
        // it cannot count a blank message.
        let recorder = RecordingAccessibilityAnnouncer()
        recorder.announce("   ", priority: .low)
        #expect(recorder.messages.isEmpty)
    }

    @Test func testCancellationAndFailureMessages() {
        #expect(
            AccessibilityAnnouncementEvent.importCancelled.message == "Import cancelled."
        )
        #expect(
            AccessibilityAnnouncementEvent.importFailed(message: "bad zip").message
                .contains("bad zip")
        )
        #expect(
            AccessibilityAnnouncementEvent.exportFailed(message: "disk full").message
                .contains("disk full")
        )
        #expect(
            AccessibilityAnnouncementEvent.exportCompleted(name: "summary.png").message == "Exported summary.png."
        )
    }

}
