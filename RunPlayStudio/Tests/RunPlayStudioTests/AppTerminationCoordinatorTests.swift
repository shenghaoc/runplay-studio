import AppKit
import Testing
@testable import RunPlayStudio

@MainActor
private final class RecordingTerminatingSession: AppSessionTerminating {
    private(set) var flushCount = 0

    func pauseReplayAndFlush() async {
        flushCount += 1
        await Task.yield()
    }
}

@MainActor
@Suite struct AppTerminationCoordinatorTests {
    @Test(.timeLimit(.minutes(1))) func testTerminationWaitsForSessionFlushBeforeReplying() async {
        let session = RecordingTerminatingSession()
        let coordinator = AppTerminationCoordinator()
        coordinator.sessionController = session

        // A stream, not a continuation: when the time limit cancels the test,
        // the wait for the reply ends with nil.
        let (replies, replied) = AsyncStream.makeStream(of: Bool.self)
        coordinator.terminationReply = { _, shouldTerminate in
            replied.yield(shouldTerminate)
            replied.finish()
        }

        let reply = coordinator.applicationShouldTerminate(NSApplication.shared)

        #expect(reply == .terminateLater)
        var shouldTerminate: Bool?
        for await value in replies {
            shouldTerminate = value
        }
        #expect(shouldTerminate == true)
        #expect(session.flushCount == 1)
    }
}
