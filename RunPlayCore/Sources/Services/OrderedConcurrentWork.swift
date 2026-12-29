import Foundation

/// Runs work items at the same time and gives their results in order.
@usableFromInline
enum OrderedConcurrentWork {
    /// The most items that Core works on at the same time: one per processor
    /// in use, and at most eight.
    @usableFromInline
    static let maxConcurrentItems = min(8, ProcessInfo.processInfo.activeProcessorCount)

    /// Runs `operation` for each index of `costs`, off the caller's actor, and
    /// calls `consume` on it with the results in index order.
    ///
    /// The items that run or wait for their turn are at most
    /// `maxConcurrentItems`, and cost at most `maxCost` together. An item that
    /// costs more runs alone. When `consume` returns false, the rest is
    /// cancelled.
    static func run<Output: Sendable>(
        costs: [Int],
        maxCost: Int,
        isolation: isolated (any Actor)? = #isolation,
        operation: @escaping @Sendable (Int) async -> Output,
        consume: (Int, Output) async -> Bool
    ) async {
        let width = maxConcurrentItems
        await withTaskGroup(of: (Int, Output).self) { group in
            var next = 0
            var heldCost = 0
            var finished: [Int: Output] = [:]
            for index in costs.indices {
                while next < costs.count, next < index + width, heldCost == 0 || heldCost + costs[next] <= maxCost {
                    heldCost += costs[next]
                    group.addTask(name: "orderedConcurrentWork") { [next] in (next, await operation(next)) }
                    next += 1
                }
                while finished[index] == nil, let (position, output) = await group.next() {
                    finished[position] = output
                }
                guard let output = finished.removeValue(forKey: index), await consume(index, output) else {
                    group.cancelAll()
                    return
                }
                heldCost -= costs[index]
            }
        }
    }
}
