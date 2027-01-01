import Foundation

/// What a scan found in a Strava export, a FIT file with several runs, an
/// Apple Health export or a Garmin Connect list. An activity that is not a run is in none of the counts.
public struct WorkoutBatchScanCounts: Hashable, Sendable {
    /// Runs the import adds.
    public var newCount: Int
    public var alreadyImportedCount: Int
    /// Runs that overlap one in the library. The import skips them.
    public var possibleDuplicateCount: Int
    public var unreadableCount: Int

    public init(
        newCount: Int = 0,
        alreadyImportedCount: Int = 0,
        possibleDuplicateCount: Int = 0,
        unreadableCount: Int = 0
    ) {
        self.newCount = newCount
        self.alreadyImportedCount = alreadyImportedCount
        self.possibleDuplicateCount = possibleDuplicateCount
        self.unreadableCount = unreadableCount
    }
}

/// How far a batch import is.
public struct WorkoutBatchImportProgress: Hashable, Sendable {
    public var completedCount: Int
    public var totalCount: Int

    public init(completedCount: Int = 0, totalCount: Int = 0) {
        self.completedCount = completedCount
        self.totalCount = totalCount
    }
}

/// The result of a batch import.
public struct WorkoutBatchImportReport: Hashable, Sendable {
    /// A run that was not imported, and why.
    public struct Failure: Hashable, Sendable {
        public var name: String
        public var reason: String
    }

    /// The runs now in the library. Empty unless the commit succeeded.
    public var importedWorkoutIDs: [UUID] = []
    /// The newest imported run.
    public var selectedWorkoutID: UUID?
    /// Runs that the import found in the library or twice in the batch.
    public var skippedCount = 0
    /// Imported runs that have no route.
    public var withoutRouteCount = 0
    /// Runs that the scan could not read, so the import never tried them.
    public var unreadableInScanCount = 0
    public var failures: [Failure] = []
    /// The DEM correction of each staged run, in import order.
    public var elevationCorrections: [DEMElevationCorrection?] = []
    public var wasCancelled = false
    public var commitFailed = false
    /// Why the source ended the import early. The runs before that are saved.
    public var stopReason: String?
    /// Runs that the import did not try, because it ended early.
    public var untriedCount = 0
    public var errorMessage: String?

    public init() {}

    public var importedCount: Int { importedWorkoutIDs.count }
}

/// Opaque handle for a staged library batch transaction.
public struct WorkoutLibraryBatchToken: Hashable, Sendable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

enum WorkoutBatchImportError: Error, LocalizedError, Equatable, Sendable {
    /// The library already has a batch import in progress.
    case batchConflict

    var errorDescription: String? {
        coreLocalized("Another library change is already in progress.")
    }
}

/// What a batch importer made of one run.
enum WorkoutBatchItem: Sendable {
    /// A workout to stage. `withoutRoute` marks a run built from its totals.
    case workout(RunWorkout, withoutRoute: Bool = false)
    /// Already in the library, or twice in the batch.
    case skipped
    case failed(WorkoutBatchImportReport.Failure)
}

/// One run after its source is read: a value to parse, its result, or the
/// reason to read no more runs.
enum WorkoutBatchRead<Value: Sendable>: Sendable {
    /// `byteCount` is the size of the run's file.
    case parse(Value, byteCount: Int)
    case item(WorkoutBatchItem)
    case stop(String)
}

/// The one loop that every batch import runs.
enum WorkoutBatchImport {
    /// No further file is read while the runs that are not staged yet came
    /// from more bytes than this. With one more file of the largest size,
    /// that is what two of the largest files take.
    static let maxHeldBytes = WorkoutImportResourceLimits.maxSourceFileBytes

    private struct StagedRun {
        let id: UUID
        let startDate: Date?
        let withoutRoute: Bool
    }

    /// Reads `count` runs in order, parses up to `parseWindow` of them at the
    /// same time, and stages them in order. Large files narrow that window
    /// (`maxHeldBytes`). Commits once at the end.
    ///
    /// A cancelled import, a failed commit and a thrown error each roll the
    /// batch back, so the library is unchanged. `read` runs on the caller's
    /// actor; `parse` runs outside it.
    static func run<Value: Sendable>(
        count: Int,
        unreadableInScanCount: Int,
        parseWindow: Int = 1,
        into storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection?,
        isolation: isolated (any Actor)? = #isolation,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void,
        read: (Int) async throws -> WorkoutBatchRead<Value>,
        parse: @escaping @Sendable (Value) async throws -> WorkoutBatchItem
    ) async throws -> WorkoutBatchImportReport {
        var report = WorkoutBatchImportReport()
        report.unreadableInScanCount = unreadableInScanCount
        guard count > 0 else { return report }

        let batch: WorkoutLibraryBatchToken
        do {
            batch = try await storeActor.beginBatchImport()
        } catch is CancellationError {
            report.wasCancelled = true
            return report
        } catch {
            throw WorkoutBatchImportError.batchConflict
        }

        var staged: [StagedRun] = []
        do {
            try await withThrowingTaskGroup(of: (Int, WorkoutBatchItem).self) { group in
                var nextRead = 0
                var end = count
                var items: [Int: WorkoutBatchItem] = [:]
                var heldBytes: [Int: Int] = [:]
                for index in 0..<count {
                    try Task.checkCancellation()
                    while nextRead < end, nextRead < index + max(1, parseWindow),
                          heldBytes.values.reduce(0, +) <= maxHeldBytes {
                        switch try await read(nextRead) {
                        case .item(let item):
                            items[nextRead] = item
                        case .parse(let value, let byteCount):
                            heldBytes[nextRead] = byteCount
                            group.addTask(name: "parseBatchWorkout") { [nextRead] in
                                (nextRead, try await parse(value))
                            }
                        case .stop(let reason):
                            report.stopReason = reason
                            report.untriedCount = count - nextRead
                            end = nextRead
                        }
                        nextRead += 1
                    }
                    guard index < end else { break }
                    while items[index] == nil, let (finished, item) = try await group.next() {
                        items[finished] = item
                    }
                    heldBytes[index] = nil
                    if let item = items.removeValue(forKey: index) {
                        try await stage(
                            item, in: batch, of: storeActor,
                            elevationCorrection: elevationCorrection, staged: &staged, report: &report
                        )
                    }
                    await progress(WorkoutBatchImportProgress(completedCount: index + 1, totalCount: count))
                }
            }
            try Task.checkCancellation()

            try await commit(staged, in: batch, of: storeActor, report: &report)
            return report
        } catch is CancellationError {
            await storeActor.rollbackBatchImport(batch)
            report.wasCancelled = true
            return report
        } catch {
            await storeActor.rollbackBatchImport(batch)
            throw error
        }
    }

    /// Commits the staged runs, or rolls the batch back when there is none or
    /// the commit fails.
    private static func commit(
        _ staged: [StagedRun],
        in batch: WorkoutLibraryBatchToken,
        of storeActor: WorkoutLibraryStoreActor,
        report: inout WorkoutBatchImportReport
    ) async throws {
        guard !staged.isEmpty else {
            await storeActor.rollbackBatchImport(batch)
            return
        }
        let selectedID = newest(staged)
        do {
            report.importedWorkoutIDs = try await storeActor.commitBatchImport(batch, selectedWorkoutID: selectedID)
            report.selectedWorkoutID = selectedID
            report.withoutRouteCount = staged.count(where: \.withoutRoute)
        } catch is CancellationError {
            // The commit refuses a cancelled task before it saves anything.
            throw CancellationError()
        } catch {
            await storeActor.rollbackBatchImport(batch)
            report.commitFailed = true
            report.errorMessage = error.localizedDescription
        }
    }

    /// Records one run, and stages its workout. A workout that cannot be
    /// staged is a failure of that run only.
    private static func stage(
        _ item: WorkoutBatchItem,
        in batch: WorkoutLibraryBatchToken,
        of storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection?,
        staged: inout [StagedRun],
        report: inout WorkoutBatchImportReport
    ) async throws {
        switch item {
        case .skipped:
            report.skippedCount += 1
        case .failed(let failure):
            report.failures.append(failure)
        case .workout(var workout, let withoutRoute):
            let correction = try elevationCorrection?.apply(to: &workout, isCancelled: { Task.isCancelled })
            try Task.checkCancellation()
            let entry = StagedRun(
                id: workout.id, startDate: workout.metadata.startDate, withoutRoute: withoutRoute
            )
            let name = workout.displayName
            do {
                try await storeActor.stageWorkout(workout, in: batch)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                report.failures.append(.init(name: name, reason: error.localizedDescription))
                return
            }
            staged.append(entry)
            report.elevationCorrections.append(correction)
        }
    }

    /// The newest staged workout. Of two with the same start, the later one.
    private static func newest(_ staged: [StagedRun]) -> UUID? {
        var best: StagedRun?
        for entry in staged
        where best == nil || (entry.startDate ?? .distantPast) >= (best?.startDate ?? .distantPast) {
            best = entry
        }
        return best?.id
    }
}
