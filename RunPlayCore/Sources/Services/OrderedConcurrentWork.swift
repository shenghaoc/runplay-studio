import Foundation

/// Runs work items at the same time and gives their results in order.
@usableFromInline
enum OrderedConcurrentWork {
    /// The most items that Core works on at the same time: one per processor
    /// in use, and at most eight.
    @usableFromInline
    static let maxConcurrentItems = min(8, ProcessInfo.processInfo.activeProcessorCount)
}
