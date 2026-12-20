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

        let shouldTerminate = await withCheckedContinuation { replied in
            coordinator.terminationReply = { _, shouldTerminate in
                replied.resume(returning: shouldTerminate)
            }

            let reply = coordinator.applicationShouldTerminate(NSApplication.shared)

            #expect(reply == .terminateLater)
        }
        #expect(shouldTerminate)
        #expect(session.flushCount == 1)
    }
}
