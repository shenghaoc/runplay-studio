import Foundation
import Synchronization

/// A cancellable suspension point for test doubles. It uses `AsyncStream`
/// rather than a hand-written continuation or a sleep: cancellation finishes
/// the stream and makes the suspended call throw `CancellationError`.
nonisolated final class TestCancellationGate: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        let pair = AsyncStream<Void>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    func suspendUntilCancelled() async throws {
        try await withTaskCancellationHandler {
            for await _ in stream {}
            try Task.checkCancellation()
        } onCancel: { [continuation] in
            continuation.finish()
        }
    }
}

/// Holds synchronous worker code until its task is cancelled, for at most
/// five seconds, so a test can see which workers were told to stop.
nonisolated final class HeldWorker: Sendable {
    private let started: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private let cancellations = Mutex(0)

    init() {
        (started, continuation) = AsyncStream<Void>.makeStream()
    }

    var cancellationCount: Int { cancellations.withLock { $0 } }

    /// Returns when one more worker has started.
    func waitForStart() async {
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
    }

    func hold(isCancelled: @Sendable () -> Bool) {
        continuation.yield()
        let deadline = Date().addingTimeInterval(5)
        while !isCancelled(), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if isCancelled() { cancellations.withLock { $0 += 1 } }
    }
}
