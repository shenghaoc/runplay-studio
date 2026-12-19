import Foundation

/// Errors specific to actor-level library operations.
public enum WorkoutLibraryStoreError: Error, LocalizedError, Equatable {
    /// The workout ID already exists in the manifest.
    case duplicateWorkoutID(UUID)
    /// The manifest was committed but the workout file could not be deleted.
    case orphanedFile(UUID, underlyingError: String)
    /// The workout ID is not present in the library manifest.
    case workoutNotInLibrary(UUID)
    /// Metadata validation failed.
    case invalidMetadata(String)
    /// Tag validation or mutation failed.
    case invalidTag(String)
    /// Smart collection validation or mutation failed.
    case invalidSmartCollection(String)
    /// A referenced tag ID is not in the library.
    case tagNotFound(UUID)
    /// A referenced smart collection ID is not in the library.
    case smartCollectionNotFound(UUID)
    /// A referenced route group ID is not in the library.
    case routeGroupNotFound(UUID)
    /// Route group validation or mutation failed.
    case invalidRouteGroup(String)

    public var errorDescription: String? {
        switch self {
        case .duplicateWorkoutID(let id):
            return coreLocalized("Workout \(id.uuidString) already exists in the library")
        case .orphanedFile(let id, let detail):
            return coreLocalized("Workout \(id.uuidString) was removed from the library, but its file could not be deleted: \(detail)")
        case .workoutNotInLibrary(let id):
            return coreLocalized("Workout \(id.uuidString) is not in the library")
        case .invalidMetadata(let detail):
            return detail
        case .invalidTag(let detail):
            return detail
        case .invalidSmartCollection(let detail):
            return detail
        case .tagNotFound(let id):
            return coreLocalized("Tag \(id.uuidString) is not in the library")
        case .smartCollectionNotFound(let id):
            return coreLocalized("Smart collection \(id.uuidString) is not in the library")
        case .routeGroupNotFound(let id):
            return coreLocalized("Route group \(id.uuidString) is not in the library")
        case .invalidRouteGroup(let detail):
            return detail
        }
    }
}

/// Actor that provides high-level transactional workout library operations.
///
/// All file I/O and manifest coordination is serialized through this actor.
/// The underlying `WorkoutLibraryPersisting` implementation is never
/// accessed directly from outside.
public actor WorkoutLibraryStoreActor {

    private let store: any WorkoutLibraryPersisting

    /// The store's batch-staging role, when it has one. Without it a batch
    /// cannot stage or promote, and there is no staging to remove.
    private let staging: (any WorkoutBatchStaging)?

    /// Deterministic test seam for the representative loader used by
    /// `assignRouteGroups`: when non-`nil`, awaited inside the loader after
    /// each representative snapshot load, opening the pass's suspension
    /// window so tests can interleave other actor work (a delete) before
    /// the manifest write. Production never sets it; internal so it is not
    /// part of the public API.
    private var routeGroupRepresentativeLoaderSuspension: (@Sendable () async -> Void)?

    /// Route-group merges committed while at least one `assignRouteGroups`
    /// pass is suspended, as merged-away source ID → merge target ID.
    ///
    /// The manifest records only a merge's end state, which cannot be told
    /// apart from a group emptying out; this journal records the operation,
    /// so a pass that matched a newcomer into a group merged away inside
    /// its window can land it in the merge target on its own write instead
    /// of leaving it to the next pass. Lifetime: `mergeRouteGroups` appends
    /// only while a pass is in flight, a re-cluster clears it (its groups
    /// replace everything the entries describe), and it is emptied when the
    /// last in-flight pass finishes. It is actor-isolated in-memory state,
    /// never persisted: every read and write happens inside a synchronous
    /// actor section, so it has no lost-update surface of its own, and a
    /// merge it does not know about still falls back to the backlog marker.
    private var routeGroupMergeJournal: [UUID: UUID] = [:]

    /// Number of `assignRouteGroups` passes between their pre-await manifest
    /// read and their final write; gates `routeGroupMergeJournal`.
    private var inFlightRouteGroupAssignmentPassCount = 0

    /// Counts changes to the library's workout files. `loadLibrary` decodes
    /// outside the actor; a change while it does so makes it drop what it
    /// decoded and read the files again.
    private var workoutWriteGeneration = 0

    /// Writes to each workout file. An upgrade prepared off the actor is
    /// dropped when its file was written meanwhile.
    private var workoutFileWrites: [UUID: Int] = [:]

    /// Outdated workouts that a deferred load left for
    /// `upgradeOutdatedWorkouts`, in manifest order.
    private var pendingUpgradeIDs: [UUID] = []

    /// Whether an `upgradeOutdatedWorkouts` pass is running.
    private var isUpgradingOutdatedWorkouts = false

    /// Installs the representative-loader suspension test seam. Internal
    /// test access to the stored property above; production never calls it.
    func setRouteGroupRepresentativeLoaderSuspension(_ hook: (@Sendable () async -> Void)?) {
        routeGroupRepresentativeLoaderSuspension = hook
    }

    /// Create a store actor on a store that persists the library and stages
    /// batch imports, as `FileWorkoutLibraryStore` does.
    ///
    /// The staging role is part of the parameter type, so a store without it
    /// is refused at compile time; see `init(persistenceOnlyStore:)`.
    ///
    /// - Parameter store: The low-level storage implementation (injectable
    ///   for testing).
    public init(store: some WorkoutLibraryPersisting & WorkoutBatchStaging) {
        self.store = store
        self.staging = store
    }

    /// Create a store actor on a store that persists the library but cannot
    /// stage a batch import.
    ///
    /// Every other operation works as with `init(store:)`. A batch import
    /// begins, but `stageWorkout(_:in:)` throws
    /// `WorkoutLibraryError.writeFailed` at the first workout, and there is
    /// no staging to remove or recover.
    ///
    /// - Parameter store: The low-level storage implementation (injectable
    ///   for testing).
    public init(persistenceOnlyStore store: some WorkoutLibraryPersisting) {
        self.store = store
        self.staging = nil
    }

    // MARK: - Load Library

    /// Load the summaries of readable workouts without removing unreadable
    /// snapshots or their entries.
    ///
    /// This replaces the synchronous `WorkoutLibraryLoader` with actor-isolated logic.
    ///
    /// Each workout is decoded in full and reduced to its `WorkoutSummary` at
    /// once, so the library's routes are never in memory together. Views that
    /// need a route load the workout with `loadWorkout(id:)`.
    ///
    /// Workout files are decoded concurrently. Everything that depends on
    /// order (upgrading, re-saving, warnings, the returned list) runs serially
    /// in manifest order, so the result and the files written are those of a
    /// serial load. While the decode is in flight the actor serves other
    /// calls; if one of them changes a workout file, the decoded workouts are
    /// dropped and the files are read again, serially.
    public func loadLibrary() async -> WorkoutLibraryLoadResult {
        await loadLibrary(decodeWidth: Self.defaultDecodeWidth)
    }

    /// `loadLibrary()`, optionally leaving outdated workouts as they are.
    ///
    /// With `deferringUpgrades`, an outdated workout's summary is the stored
    /// one, nothing is rewritten, and `upgradeOutdatedWorkouts(progress:)`
    /// upgrades the workouts afterwards. `loadWorkout(id:)` upgrades a
    /// workout in memory meanwhile.
    public func loadLibrary(deferringUpgrades: Bool) async -> WorkoutLibraryLoadResult {
        await loadLibrary(decodeWidth: Self.defaultDecodeWidth, deferringUpgrades: deferringUpgrades)
    }

    /// `loadLibrary()` with an explicit number of concurrent decodes; 1 loads
    /// serially. Internal so tests can compare the two.
    func loadLibrary(decodeWidth: Int, deferringUpgrades: Bool = false) async -> WorkoutLibraryLoadResult {
        recoverStaleState()
        let prefetched = await prefetchWorkouts(width: decodeWidth, upgrading: !deferringUpgrades)
        return finishLoad(prefetched: prefetched, deferringUpgrades: deferringUpgrades)
    }

    // MARK: - Deferred upgrades

    /// How many outdated workouts the last deferred load left to upgrade.
    public var outdatedWorkoutCount: Int {
        pendingUpgradeIDs.count
    }

    /// Upgrades this workout next, when it is still waiting.
    public func prioritizeUpgrade(of workoutID: UUID) {
        guard let index = pendingUpgradeIDs.firstIndex(of: workoutID), index > 0 else { return }
        pendingUpgradeIDs.remove(at: index)
        pendingUpgradeIDs.insert(workoutID, at: 0)
    }

    /// One round of `upgradeOutdatedWorkouts`.
    public struct UpgradeProgress: Sendable, Equatable {
        /// Workouts done so far, including ones deleted meanwhile.
        public let completed: Int
        /// `completed` plus the workouts still waiting.
        public let total: Int
        /// The summaries of the workouts this round upgraded.
        public let upgraded: [WorkoutSummary]
    }

    /// Upgrades the workouts a deferred load left outdated, a few at a time.
    ///
    /// At most `width` workouts are decoded and upgraded at once, off the
    /// actor. Each is saved on the actor as soon as it is done, and the next
    /// workout in the queue starts, so a prioritized workout starts next and
    /// other library operations run between saves. A workout whose file
    /// another operation wrote meanwhile goes back into the queue; one
    /// deleted meanwhile is skipped. A failed save leaves the file for the
    /// next launch. Cancelling the calling task starts no further workouts.
    /// Progress is reported every 32 workouts and at the end. Returns the
    /// warnings the upgrades raised. A second call while a pass runs returns
    /// at once.
    public func upgradeOutdatedWorkouts(
        progress: @Sendable (UpgradeProgress) async -> Void
    ) async -> [String] {
        await upgradeOutdatedWorkouts(width: Self.defaultDecodeWidth, progress: progress)
    }

    func upgradeOutdatedWorkouts(
        width: Int,
        reportEvery: Int = 32,
        progress: @Sendable (UpgradeProgress) async -> Void
    ) async -> [String] {
        guard !isUpgradingOutdatedWorkouts else { return [] }
        isUpgradingOutdatedWorkouts = true
        defer { isUpgradingOutdatedWorkouts = false }
        let store = store
        var pass = await withTaskGroup(of: (UUID, Int, DecodedWorkout).self) { group in
            var pass = UpgradePass(listed: listedWorkoutIDs())
            var inFlight = 0
            func startNext() {
                while inFlight < max(1, width), !Task.isCancelled, let id = nextUpgradeID(listed: &pass.listed) {
                    let written = workoutFileWrites[id, default: 0]
                    group.addTask(name: "upgradeLibraryWorkout") {
                        (id, written, Result { try Self.decodeUpgrading(id: id, from: store) })
                    }
                    inFlight += 1
                }
            }
            startNext()
            while let (id, written, result) = await group.next() {
                inFlight -= 1
                finishUpgrade(of: id, written: written, result: result, pass: &pass)
                startNext()
                if pass.unreported.count >= max(1, reportEvery) || inFlight == 0 {
                    await progress(pass.report(waiting: pendingUpgradeIDs.count + inFlight))
                }
            }
            return pass
        }
        if !pass.unreported.isEmpty {
            await progress(pass.report(waiting: pendingUpgradeIDs.count))
        }
        return pass.warnings
    }

    /// The running state of one `upgradeOutdatedWorkouts` pass.
    private struct UpgradePass {
        var listed: Set<UUID>
        var completed = 0
        var warnings: [String] = []
        var upgraded: [WorkoutSummary] = []
        var unreported: [UUID] = []

        mutating func report(waiting: Int) -> UpgradeProgress {
            defer {
                upgraded = []
                unreported = []
            }
            return UpgradeProgress(completed: completed, total: completed + waiting, upgraded: upgraded)
        }
    }

    private func listedWorkoutIDs() -> Set<UUID> {
        Set((try? store.loadManifest().workoutIDs) ?? [])
    }

    /// The next queued workout that the library still lists. The listing is
    /// read again for an ID it lacks, which a reload may have added.
    private func nextUpgradeID(listed: inout Set<UUID>) -> UUID? {
        while !pendingUpgradeIDs.isEmpty {
            let id = pendingUpgradeIDs.removeFirst()
            if !listed.contains(id) {
                listed = listedWorkoutIDs()
            }
            if listed.contains(id) {
                return id
            }
        }
        return nil
    }

    private func finishUpgrade(
        of id: UUID,
        written: Int,
        result: DecodedWorkout,
        pass: inout UpgradePass
    ) {
        guard workoutFileWrites[id, default: 0] == written else {
            pass.listed = listedWorkoutIDs()
            if pass.listed.contains(id), !pendingUpgradeIDs.contains(id) {
                pendingUpgradeIDs.append(id)
            } else {
                pass.completed += 1
                pass.unreported.append(id)
            }
            return
        }
        pass.completed += 1
        pass.unreported.append(id)
        if let summary = commitUpgrade(result, of: id, warnings: &pass.warnings) {
            pass.upgraded.append(summary)
        }
    }

    /// Saves one upgrade of `upgradeOutdatedWorkouts` and returns the
    /// upgraded summary, or `nil` when the workout was current or unreadable.
    private func commitUpgrade(
        _ result: DecodedWorkout,
        of id: UUID,
        warnings: inout [String]
    ) -> WorkoutSummary? {
        let decoded: DecodedSnapshot
        do {
            decoded = try result.get()
        } catch {
            warnings.append(error.localizedDescription)
            return nil
        }
        guard case .upgraded(let summary, let save, let upgradeWarnings) = decoded else { return nil }
        warnings.append(contentsOf: upgradeWarnings)
        if let save {
            var prefetched: [UUID: DecodedWorkout] = [:]
            finishUpgradeSave(
                of: summary.id,
                shortID: String(id.uuidString.prefix(8)),
                prefetched: &prefetched,
                warnings: &warnings
            ) {
                try commitPreparedSave(save.get())
            }
        }
        return summary
    }

    /// Decode the manifest's workouts concurrently, or return nothing when
    /// there is nothing to decode that way or a file changed meanwhile. Each
    /// task also upgrades an outdated workout, the costly part of a load
    /// after a version bump, so upgrades run in parallel; `loadWorkouts`
    /// still saves them one by one on the actor.
    private func prefetchWorkouts(width: Int, upgrading: Bool) async -> [UUID: DecodedWorkout] {
        // A manifest that cannot be read is reported by `finishLoad`.
        guard width > 1, let ids = try? store.loadManifest().workoutIDs, ids.count > 1 else { return [:] }
        let generation = workoutWriteGeneration
        let store = store
        let decoded = await Self.decodeConcurrently(ids, width: width, taskName: "decodeLibraryWorkout") {
            upgrading ? try Self.decodeUpgrading(id: $0, from: store) : try Self.decode(id: $0, from: store)
        }
        return generation == workoutWriteGeneration ? decoded : [:]
    }

    /// What loading keeps of a decoded file.
    private enum DecodedSnapshot: Sendable {
        case current(WorkoutSummary)
        /// Upgraded and saved again before it is summarized.
        case outdated(RunWorkout)
        /// Outdated and already upgraded off the actor, with the warnings
        /// the upgrade raised. `save` is the prepared rewrite, or `nil` when
        /// the upgrade failed and the file stays as it is.
        case upgraded(WorkoutSummary, save: Result<PreparedWorkoutSave, any Error>?, warnings: [String])
    }

    private typealias DecodedWorkout = Result<DecodedSnapshot, any Error>

    private nonisolated static func decode(
        id: UUID,
        from store: any WorkoutLibraryPersisting
    ) throws -> DecodedSnapshot {
        let workout = try store.loadWorkout(id: id)
        return WorkoutLibraryLoadRepair.needsUpgrade(workout) ? .outdated(workout) : .current(WorkoutSummary(workout))
    }

    /// `decode`, then the upgrade of an outdated workout and the checks and
    /// encoding of its rewrite, off the actor.
    private nonisolated static func decodeUpgrading(
        id: UUID,
        from store: any WorkoutLibraryPersisting
    ) throws -> DecodedSnapshot {
        let snapshot = try decode(id: id, from: store)
        guard case .outdated(var workout) = snapshot else { return snapshot }
        var warnings: [String] = []
        let didUpgrade = WorkoutLibraryLoadRepair.upgradeIfNeeded(
            &workout,
            shortID: String(id.uuidString.prefix(8)),
            warnings: &warnings
        )
        let save = didUpgrade ? Result { try store.prepareWorkoutSave(workout) } : nil
        return .upgraded(WorkoutSummary(workout), save: save, warnings: warnings)
    }

    private static var defaultDecodeWidth: Int {
        max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    }

    /// Read `ids` with at most `width` reads in flight. Each read is a child
    /// task named `taskName`, which is how Instruments labels it.
    private nonisolated static func decodeConcurrently<Value: Sendable>(
        _ ids: [UUID],
        width: Int,
        taskName: String,
        read: @escaping @Sendable (UUID) throws -> Value
    ) async -> [UUID: Result<Value, any Error>] {
        await withTaskGroup(of: (UUID, Result<Value, any Error>).self) { group in
            var decoded = [UUID: Result<Value, any Error>](minimumCapacity: ids.count)
            var pending = ids.makeIterator()
            func addNext() {
                guard let id = pending.next() else { return }
                group.addTask(name: taskName) { (id, Result { try read(id) }) }
            }
            for _ in 0..<width {
                addNext()
            }
            while let (id, result) = await group.next() {
                decoded[id] = result
                addNext()
            }
            return decoded
        }
    }

    /// The part of `loadLibrary` that reads and repairs the manifest, without
    /// suspending.
    private func finishLoad(
        prefetched: [UUID: DecodedWorkout],
        deferringUpgrades: Bool
    ) -> WorkoutLibraryLoadResult {
        pendingUpgradeIDs = []
        do {
            let manifest = try store.loadManifest()
            guard !manifest.workoutIDs.isEmpty else {
                return loadEmptyLibrary(manifest)
            }

            let read = loadWorkouts(
                ids: manifest.workoutIDs,
                prefetched: prefetched,
                deferringUpgrades: deferringUpgrades
            )
            var seenOutdated = Set<UUID>()
            pendingUpgradeIDs = read.outdatedIDs.filter { seenOutdated.insert($0).inserted }
            let loaded = read.loaded
            let unloadableIDs = read.unloadableIDs
            var warnings = read.warnings

            let repair = WorkoutLibraryLoadRepair.repairedManifest(manifest, loadedIDs: read.loadedIDs)
            let workingManifest = repair.manifest
            let organizationReport = repair.organizationReport
            let manifestNeedsRepair = repair.needsRepair
            let selectedWorkoutID = repair.selectedWorkoutID
            var favoriteIDs = repair.favoriteIDs

            if !organizationReport.warnings.isEmpty {
                warnings.append(contentsOf: organizationReport.warnings)
            }

            if manifestNeedsRepair {
                do {
                    try store.saveManifest(workingManifest)
                    favoriteIDs = workingManifest.favoriteWorkoutIDs
                } catch {
                    warnings.append(coreLocalized("Could not repair library manifest: \(error.localizedDescription)"))
                }
            }

            var organization = WorkoutLibraryOrganizationSnapshot(
                tags: workingManifest.tags,
                tagAssignments: workingManifest.tagAssignments,
                smartCollections: workingManifest.smartCollections,
                routeGroups: workingManifest.routeGroups,
                routeGroupAssignments: workingManifest.routeGroupAssignments
            )
            organization.unloadableWorkoutIDs = unloadableIDs
            guard !loaded.isEmpty else {
                return .demos(
                    errorMessage: warnings.isEmpty
                        ? nil
                        : coreLocalized("Library recovery:\n\(warnings.joined(separator: "\n"))"),
                    organization: organization,
                    manifestPresent: true
                )
            }
            let warning = warnings.isEmpty
                ? nil
                : coreLocalized("Library warnings:\n\(warnings.joined(separator: "\n"))")
            return .workouts(
                loaded,
                selectedWorkoutID: selectedWorkoutID,
                favoriteWorkoutIDs: favoriteIDs,
                organization: organization,
                warning: warning
            )
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                return .demos(errorMessage: nil)
            }
            return .demos(errorMessage: coreLocalized("Failed to load library: \(error.localizedDescription)"))
        } catch {
            return .demos(errorMessage: coreLocalized("Unexpected error loading library: \(error.localizedDescription)"))
        }
    }

    /// An empty library still shows demos, but keeps user-defined tags and
    /// smart collections. Only assignments (no workouts) plus selection and
    /// favourites that cannot apply without library rows are dropped, and the
    /// repaired manifest is saved when anything changed.
    private func loadEmptyLibrary(_ manifest: WorkoutLibraryManifest) -> WorkoutLibraryLoadResult {
        let (repaired, needsPersist) = WorkoutLibraryLoadRepair.repairedEmptyManifest(manifest)
        if needsPersist {
            do {
                try store.saveManifest(repaired)
            } catch {
                return .demos(
                    errorMessage: coreLocalized("Could not repair the empty library manifest: \(error.localizedDescription)"),
                    organization: WorkoutLibraryOrganizationSnapshot(
                        tags: repaired.tags,
                        smartCollections: repaired.smartCollections
                    ),
                    manifestPresent: true
                )
            }
        }
        return .demos(
            errorMessage: nil,
            organization: WorkoutLibraryOrganizationSnapshot(
                tags: repaired.tags,
                tagAssignments: [],
                smartCollections: repaired.smartCollections
            ),
            manifestPresent: true
        )
    }

    /// What `loadWorkouts` read.
    private struct LoadedWorkouts {
        var loaded: [WorkoutSummary] = []
        var loadedIDs: [UUID] = []
        var unloadableIDs: [UUID] = []
        /// Outdated workouts a deferred load left as they are.
        var outdatedIDs: [UUID] = []
        var warnings: [String] = []
    }

    /// The summaries of the workouts in the store, upgrading and re-saving an
    /// outdated workout unless `deferringUpgrades`. A workout that cannot be
    /// read is kept in the manifest: its ID is listed as unloadable, with its
    /// error as a warning.
    private func loadWorkouts(
        ids: [UUID],
        prefetched: [UUID: DecodedWorkout],
        deferringUpgrades: Bool
    ) -> LoadedWorkouts {
        var prefetched = prefetched
        var read = LoadedWorkouts()

        // Files this load rewrote. A save prepared against one of them is
        // stale, so that workout is decoded and upgraded again.
        var rewrittenIDs = Set<UUID>()

        for id in ids {
            let shortID = String(id.uuidString.prefix(8))
            do {
                // Taken out, so an ID listed twice is read again after a
                // possible re-save, as a serial load reads it.
                var decoded = try prefetched.removeValue(forKey: id)?.get() ?? Self.decode(id: id, from: store)
                if case .upgraded(_, .success(let save)?, _) = decoded, rewrittenIDs.contains(save.workoutID) {
                    decoded = try Self.decode(id: id, from: store)
                }
                read.loadedIDs.append(id)

                switch decoded {
                case .current(let summary):
                    read.loaded.append(summary)
                case .outdated(let workout) where deferringUpgrades:
                    read.loaded.append(WorkoutSummary(workout))
                    read.outdatedIDs.append(id)
                case .outdated(var workout):
                    let upgraded = WorkoutLibraryLoadRepair.upgradeIfNeeded(&workout, shortID: shortID, warnings: &read.warnings)
                    read.loaded.append(WorkoutSummary(workout))
                    guard upgraded else { continue }
                    finishUpgradeSave(of: workout.id, shortID: shortID, prefetched: &prefetched, warnings: &read.warnings) {
                        try saveWorkoutFile(workout)
                    }
                    rewrittenIDs.insert(workout.id)
                case .upgraded(let summary, let save, let upgradeWarnings):
                    read.warnings.append(contentsOf: upgradeWarnings)
                    read.loaded.append(summary)
                    guard let save else { continue }
                    finishUpgradeSave(of: summary.id, shortID: shortID, prefetched: &prefetched, warnings: &read.warnings) {
                        try commitPreparedSave(save.get())
                    }
                    rewrittenIDs.insert(summary.id)
                }
            } catch {
                read.unloadableIDs.append(id)
                read.warnings.append(error.localizedDescription)
            }
        }
        return read
    }

    // MARK: - Full Workouts

    /// Reads the file outside the actor: opening a workout does not wait for a
    /// library pass. A file is replaced atomically, so the read sees a
    /// complete workout.
    public nonisolated func loadWorkout(id: UUID) async throws -> RunWorkout {
        try Self.readUpgraded(id: id, from: store)
    }

    public nonisolated func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        let store = store
        // Each file is read once; an ID listed twice gets the same workout at
        // both positions.
        var seen = Set<UUID>()
        let distinct = ids.filter { seen.insert($0).inserted }
        let read = await Self.decodeConcurrently(distinct, width: Self.defaultDecodeWidth, taskName: "readWorkout") {
            try Task.checkCancellation()
            return try Self.readUpgraded(id: $0, from: store)
        }
        return try ids.map { id in
            guard let result = read[id] else { throw WorkoutLibraryError.workoutFileMissing(id) }
            return try result.get()
        }
    }

    private nonisolated static func readUpgraded(
        id: UUID,
        from store: any WorkoutLibraryPersisting
    ) throws -> RunWorkout {
        var workout = try store.loadWorkout(id: id)
        // `loadLibrary` reported these warnings and retries the save at the
        // next launch.
        var reported: [String] = []
        _ = WorkoutLibraryLoadRepair.upgradeIfNeeded(
            &workout,
            shortID: String(id.uuidString.prefix(8)),
            warnings: &reported
        )
        return workout
    }

    // MARK: - Workout Files

    private func saveWorkoutFile(_ workout: RunWorkout) throws {
        noteWrite(to: workout.id)
        try store.saveWorkout(workout)
    }

    private func commitPreparedSave(_ save: PreparedWorkoutSave) throws {
        noteWrite(to: save.workoutID)
        try store.commitPreparedWorkoutSave(save)
    }

    private func noteWrite(to workoutID: UUID) {
        workoutWriteGeneration += 1
        workoutFileWrites[workoutID, default: 0] += 1
    }

    private func noteWrites(to workoutIDs: [UUID]) {
        for id in workoutIDs {
            noteWrite(to: id)
        }
    }

    /// The workout in its file, upgraded in memory when outdated, so an edit
    /// never saves a workout in an older format over a pending upgrade.
    private func loadUpgradedWorkout(id: UUID) throws -> RunWorkout {
        try Self.readUpgraded(id: id, from: store)
    }

    /// Writes an upgraded workout during a load. The save replaces the file
    /// under the workout's own ID, which a snapshot filed under another ID
    /// shares with a later entry, so a prefetched copy of that file is
    /// dropped and read again, as a serial load reads it. A failed rewrite
    /// leaves the original file and the upgraded workout visible in memory;
    /// migration is retried on the next launch.
    private func finishUpgradeSave(
        of workoutID: UUID,
        shortID: String,
        prefetched: inout [UUID: DecodedWorkout],
        warnings: inout [String],
        write: () throws -> Void
    ) {
        prefetched.removeValue(forKey: workoutID)
        do {
            try write()
        } catch {
            warnings.append(
                coreLocalized("Workout \(shortID)… was upgraded in memory but could not be saved: \(error.localizedDescription)")
            )
        }
    }

    private func deleteWorkoutFile(id: UUID) throws {
        noteWrite(to: id)
        try store.deleteWorkout(id: id)
    }

    // MARK: - Add Workout

    /// Persist a workout with transactional rollback.
    ///
    /// 1. Load or create the manifest.
    /// 2. Guard against duplicate ID (idempotent no-op if already present).
    /// 3. Save the workout file.
    /// 4. Append the ID and optionally update selection.
    /// 5. Save the manifest.
    /// 6. Roll back the workout file if the manifest write fails.
    public func addWorkout(_ workout: RunWorkout, select: Bool) throws {
        try Task.checkCancellation()
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                manifest = WorkoutLibraryManifest()
            } else {
                throw error
            }
        }

        // Idempotent: if the ID is already in the manifest, skip.
        guard !manifest.workoutIDs.contains(workout.id) else {
            return
        }

        guard !store.workoutExists(id: workout.id) else {
            throw WorkoutLibraryStoreError.duplicateWorkoutID(workout.id)
        }
        try saveWorkoutFile(workout)

        manifest.workoutIDs.append(workout.id)
        if select {
            manifest.selectedWorkoutID = workout.id
        }

        do {
            try store.saveManifest(manifest)
        } catch {
            // Rollback: remove the workout file we just wrote.
            do {
                try deleteWorkoutFile(id: workout.id)
            } catch let cleanupError {
                throw WorkoutLibraryError.writeFailed(
                    coreLocalized("Could not update the manifest (\(error.localizedDescription)); cleanup of the saved workout also failed (\(cleanupError.localizedDescription))")
                )
            }
            throw error
        }
    }

    // MARK: - Delete Workout

    /// Delete a workout with transactional manifest update.
    ///
    /// 1. Load manifest, confirm the ID exists.
    /// 2. Remove the ID and optionally update selection.
    /// 3. Save the manifest.
    /// 4. Delete the workout file.
    /// 5. If file deletion fails after manifest commit, throw an orphaned-file error.
    @discardableResult
    public func deleteWorkout(id: UUID, newSelectedID: UUID?) throws -> DeleteResult {
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                // No manifest means this is a bundled demo — nothing to persist.
                return .notInManifest
            }
            throw error
        }

        guard manifest.workoutIDs.contains(id) else {
            return .notInManifest
        }

        let wasSelected = manifest.selectedWorkoutID == id
        manifest.workoutIDs.removeAll { $0 == id }
        manifest.favoriteWorkoutIDs.remove(id)
        manifest.removeTagAssignment(forWorkoutID: id)
        // Drop the deleted workout's route-group record and repair the group
        // it left (representative pin/summary and empty-group removal).
        WorkoutLibraryManifestEdits.removeDeletedWorkoutFromRouteGroup(id: id, in: &manifest) { workoutIDs, manifest in
            bestSummary(amongWorkoutIDs: workoutIDs, in: manifest)
        }
        if wasSelected {
            manifest.selectedWorkoutID = newSelectedID
        }
        manifest.migrateToCurrentVersionIfNeeded()

        try store.saveManifest(manifest)

        do {
            try deleteWorkoutFile(id: id)
        } catch {
            // Manifest already committed. The file is orphaned.
            throw WorkoutLibraryStoreError.orphanedFile(
                id,
                underlyingError: error.localizedDescription
            )
        }

        return wasSelected ? .deletedSelected : .deletedNonSelected
    }

    // MARK: - Selection

    /// Persist the selected workout ID.
    ///
    /// Actor serialization guarantees that concurrent selection writes
    /// execute in FIFO order, so the last enqueued write always wins.
    ///
    /// If no manifest exists (e.g. bundled demos), this is a silent no-op
    /// because demos are intentionally not in the user library.
    public func setSelectedWorkoutID(_ id: UUID?) throws {
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                return // Bundled demos have no persisted selection.
            }
            throw error
        }
        manifest.selectedWorkoutID = id
        try store.saveManifest(manifest)
    }

    // MARK: - Batch Import

    private struct ActiveBatch {
        let token: WorkoutLibraryBatchToken
        /// Deterministic stage order for commit.
        var stagedIDs: [UUID]
        /// O(1) membership for within-batch duplicate detection.
        var stagedIDSet: Set<UUID>
        /// Snapshot of library IDs at batch start; commit re-validates against the live manifest.
        let knownLibraryIDs: Set<UUID>
    }

    private var activeBatch: ActiveBatch?

    /// Remove stale staging left by crashed imports. Safe to call at startup.
    public func recoverStaleState() {
        guard activeBatch == nil else { return }
        try? staging?.cleanupStaleStaging()
    }

    /// Begin a staged batch import transaction.
    public func beginBatchImport() throws -> WorkoutLibraryBatchToken {
        try Task.checkCancellation()
        if activeBatch != nil {
            throw WorkoutLibraryError.writeFailed(coreLocalized("A batch import is already in progress"))
        }
        var knownLibraryIDs = Set<UUID>()
        do {
            knownLibraryIDs = Set(try store.loadManifest().workoutIDs)
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                knownLibraryIDs = []
            } else {
                throw error
            }
        }
        let token = WorkoutLibraryBatchToken()
        activeBatch = ActiveBatch(
            token: token,
            stagedIDs: [],
            stagedIDSet: [],
            knownLibraryIDs: knownLibraryIDs
        )
        return token
    }

    /// Stage a normalized workout snapshot. Does not modify the manifest.
    public func stageWorkout(_ workout: RunWorkout, in batch: WorkoutLibraryBatchToken) throws {
        try Task.checkCancellation()
        guard var active = activeBatch, active.token == batch else {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Invalid or inactive batch token"))
        }
        // Reject duplicate IDs within the batch and against the library snapshot
        // captured at beginBatchImport. commitBatchImport re-validates against
        // the live manifest before promote.
        if active.stagedIDSet.contains(workout.id) || active.knownLibraryIDs.contains(workout.id) {
            throw WorkoutLibraryStoreError.duplicateWorkoutID(workout.id)
        }

        guard let staging else {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Batch staging is not supported by this store"))
        }
        try staging.stageWorkout(workout, batchID: batch.id)
        active.stagedIDs.append(workout.id)
        active.stagedIDSet.insert(workout.id)
        activeBatch = active
    }

    /// Atomically commit all staged workouts in this batch.
    ///
    /// - Parameters:
    ///   - batch: Token from `beginBatchImport`.
    ///   - selectedWorkoutID: Preferred selection after commit (must be staged or existing).
    /// - Returns: Ordered staged IDs that were committed.
    @discardableResult
    public func commitBatchImport(
        _ batch: WorkoutLibraryBatchToken,
        selectedWorkoutID: UUID?
    ) throws -> [UUID] {
        try Task.checkCancellation()
        guard let active = activeBatch, active.token == batch else {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Invalid or inactive batch token"))
        }
        let stagedIDs = active.stagedIDs
        if stagedIDs.isEmpty {
            try staging?.removeStaging(batchID: batch.id)
            activeBatch = nil
            return []
        }

        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                manifest = WorkoutLibraryManifest()
            } else {
                throw error
            }
        }

        // Validate no staged ID is already in the library.
        for id in stagedIDs {
            if manifest.workoutIDs.contains(id) {
                try? staging?.removeStaging(batchID: batch.id)
                activeBatch = nil
                throw WorkoutLibraryStoreError.duplicateWorkoutID(id)
            }
        }

        // Promote staged files to final paths.
        do {
            guard let staging else {
                throw WorkoutLibraryError.writeFailed(coreLocalized("Batch promote is not supported by this store"))
            }
            noteWrites(to: stagedIDs)
            try staging.promoteStagedWorkouts(ids: stagedIDs, batchID: batch.id)
        } catch {
            try? staging?.removeStaging(batchID: batch.id)
            activeBatch = nil
            throw error
        }

        var updated = manifest
        updated.workoutIDs.append(contentsOf: stagedIDs)
        if let selectedWorkoutID {
            if updated.workoutIDs.contains(selectedWorkoutID) {
                updated.selectedWorkoutID = selectedWorkoutID
            }
        }

        do {
            try store.saveManifest(updated)
        } catch {
            // Rollback: delete every newly moved snapshot; preserve original manifest.
            for id in stagedIDs {
                try? deleteWorkoutFile(id: id)
            }
            try? staging?.removeStaging(batchID: batch.id)
            activeBatch = nil
            throw error
        }

        try? staging?.removeStaging(batchID: batch.id)
        activeBatch = nil
        return stagedIDs
    }

    /// Discard staging for a batch without modifying the library.
    public func rollbackBatchImport(_ batch: WorkoutLibraryBatchToken) {
        guard let active = activeBatch, active.token == batch else {
            // Still try to remove staging dir if present.
            try? staging?.removeStaging(batchID: batch.id)
            return
        }
        try? staging?.removeStaging(batchID: batch.id)
        activeBatch = nil
    }

    /// Whether a batch import is currently active.
    public var hasActiveBatch: Bool {
        activeBatch != nil
    }

    // MARK: - Personal records backfill

    /// Compute and persist personal-record windows for every library workout
    /// whose snapshot predates record computation.
    ///
    /// This is the one-off migration for existing libraries: new imports and
    /// re-analyzed snapshots already carry records from the analysis pass, so
    /// workouts with a non-`nil` `personalRecords` value are skipped and the
    /// pass is idempotent. Progress is cooperative: the calling task's
    /// cancellation is checked before every workout and again inside each
    /// detection, and either one ends the pass early and returns the partial
    /// totals rather than throwing. Cancellation is never counted as a
    /// failure — the interrupted workout simply keeps its unset marker, and
    /// every workout already saved stays saved, so the pass resumes. The loop
    /// yields between workouts so other library operations are never starved.
    /// It never runs during library load; callers trigger it explicitly (the
    /// Records workspace starts it on first open).
    public func backfillPersonalRecords(
        policy: RouteQualityPolicy = .runningDefault,
        progress: (@Sendable (PersonalRecordsBackfillUpdate) -> Void)? = nil
    ) async -> PersonalRecordsBackfillResult {
        let workoutIDs = (try? loadOrCreateManifest())?.workoutIDs ?? []
        let totals = await runWorkoutPass(
            workoutIDs: workoutIDs,
            step: { try WorkoutLibraryPassSteps.personalRecords(&$0, policy: policy) },
            report: { completed, name, workout, isSaved in
                progress?(PersonalRecordsBackfillUpdate(
                    completedCount: completed,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    computedWorkout: workout,
                    isSaved: isSaved
                ))
            }
        )
        return PersonalRecordsBackfillResult(
            computedCount: totals.changed,
            skippedCount: totals.skipped,
            failedCount: totals.failed,
            saveFailureCount: totals.saveFailures
        )
    }

    // MARK: - Training load backfill

    /// Compute and persist the heart-rate training load for every library
    /// workout whose snapshot is missing one or carries a stale profile.
    ///
    /// One rule covers both targets: a snapshot is current when
    /// `TrainingLoadSnapshot.isCurrent(for:referenceYear:)` holds; absence,
    /// a profile mismatch and a derivation rule change that affects the
    /// profile all mean recompute. New imports and re-analyzed snapshots
    /// already carry a load from the analysis pass (computed with the
    /// analyzer's profile), so after a profile change those loads are stale
    /// by exactly this rule and the pass corrects them. It is idempotent,
    /// cooperative — the calling task's cancellation is checked before every
    /// workout and inside each compute — and yields between workouts so
    /// library operations interleave. Cancellation is never counted as a
    /// failure: completed snapshots stay saved, the interrupted workout
    /// keeps its previous marker, and the pass resumes. It never runs during
    /// library load; callers trigger it explicitly.
    public func backfillTrainingLoad(
        profile: AthleteProfile,
        referenceYear: Int = Calendar.current.component(.year, from: Date()),
        progress: (@Sendable (TrainingLoadBackfillUpdate) -> Void)? = nil
    ) async -> TrainingLoadBackfillResult {
        let workoutIDs = (try? loadOrCreateManifest())?.workoutIDs ?? []
        let totals = await runWorkoutPass(
            workoutIDs: workoutIDs,
            step: {
                try WorkoutLibraryPassSteps.trainingLoad(&$0, profile: profile, referenceYear: referenceYear)
            },
            report: { completed, name, workout, isSaved in
                progress?(TrainingLoadBackfillUpdate(
                    completedCount: completed,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    computedWorkout: workout,
                    isSaved: isSaved
                ))
            }
        )
        return TrainingLoadBackfillResult(
            computedCount: totals.changed,
            skippedCount: totals.skipped,
            failedCount: totals.failed,
            saveFailureCount: totals.saveFailures
        )
    }

    // MARK: - DEM elevation

    /// Correct and persist the elevation of every library workout a pass with
    /// `source` could change (`DEMElevationCorrection.shouldRecorrect(with:)`):
    /// never-corrected workouts, those corrected from another tile set, and
    /// those with points a tile did not cover. Opted-out workouts are skipped,
    /// and a re-check that changes nothing but the correction date is neither
    /// saved nor reported as corrected.
    ///
    /// Cooperative like the other library passes: the calling task's
    /// cancellation is checked before every workout and inside each
    /// correction, completed workouts stay saved, and the next pass resumes
    /// where this one stopped. It yields between workouts and never runs
    /// during library load; callers trigger it explicitly.
    public func correctElevation(
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector = DEMElevationCorrector(),
        progress: (@Sendable (DEMElevationPassUpdate) -> Void)? = nil
    ) async -> DEMElevationPassResult {
        let workoutIDs = (try? loadOrCreateManifest())?.workoutIDs ?? []
        let tileSet = source.tileSet
        let totals = await runWorkoutPass(
            workoutIDs: workoutIDs,
            step: {
                try WorkoutLibraryPassSteps.demElevation(
                    &$0, source: source, tileSet: tileSet, corrector: corrector
                )
            },
            report: { completed, name, workout, isSaved in
                progress?(DEMElevationPassUpdate(
                    completedCount: completed,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    correctedWorkout: workout,
                    isSaved: isSaved
                ))
            }
        )
        return DEMElevationPassResult(
            correctedCount: totals.changed,
            skippedCount: totals.skipped,
            failedCount: totals.failed,
            saveFailureCount: totals.saveFailures
        )
    }

    /// Correct one library workout's elevation now and persist it. Correcting
    /// replaces any earlier record, including an opt-out.
    public func correctElevation(
        ofWorkout workoutID: UUID,
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector = DEMElevationCorrector()
    ) throws -> RunWorkout {
        var workout = try loadLibraryWorkout(workoutID)
        try corrector.correct(&workout, using: source, isCancelled: { Task.isCancelled })
        try saveWorkoutFile(workout)
        return workout
    }

    /// Choose recorded altitude for one workout, or undo that choice, and
    /// persist it.
    ///
    /// Choosing it removes the workout's DEM elevation and records the
    /// opt-out, so library passes leave the workout alone. Undoing it corrects
    /// the workout with `source` when a tile folder is set, and otherwise only
    /// clears the opt-out so a later pass includes the workout again.
    public func setUsesRecordedElevation(
        _ usesRecorded: Bool,
        ofWorkout workoutID: UUID,
        source: (any DEMTileSource)?,
        corrector: DEMElevationCorrector = DEMElevationCorrector()
    ) throws -> RunWorkout {
        var workout = try loadLibraryWorkout(workoutID)
        let isOptedOut = workout.demElevationCorrection?.outcome == .optedOut
        guard usesRecorded != isOptedOut else { return workout }

        if usesRecorded {
            try corrector.useRecordedElevation(&workout, isCancelled: { Task.isCancelled })
        } else if let source {
            try corrector.correct(&workout, using: source, isCancelled: { Task.isCancelled })
        } else {
            workout.demElevationCorrection = nil
        }
        try saveWorkoutFile(workout)
        return workout
    }

    /// Load a workout the manifest lists, as the per-workout edits do.
    private func loadLibraryWorkout(_ workoutID: UUID) throws -> RunWorkout {
        try Task.checkCancellation()
        let manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
            }
            throw error
        }
        guard manifest.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }
        return try loadUpgradedWorkout(id: workoutID)
    }

    // MARK: - Library passes

    /// Totals for one library pass.
    private struct WorkoutPassTotals {
        var changed = 0
        var skipped = 0
        var failed = 0
        var saveFailures = 0
    }

    /// Runs one library pass: for each listed workout, load it, apply `step`,
    /// save it when the step changed it, and report it.
    ///
    /// The calling task's cancellation is checked before every workout and
    /// inside each step, and either one ends the pass early with the partial
    /// totals. Cancellation is never counted as a failure: the interrupted
    /// workout keeps its previous state, everything already saved stays
    /// saved, and the next pass resumes. A workout that cannot be loaded, or
    /// whose step fails for another reason, is counted as failed and left as
    /// it was. A failed save still counts the workout as changed and reports
    /// it, so the in-memory update applies; the next pass retries the
    /// snapshot on disk. The loop yields between workouts so other library
    /// operations are never starved. `report` receives the completed count,
    /// the workout's display name, the changed workout (`nil` when the step
    /// skipped it), and whether that workout's file was written.
    private func runWorkoutPass(
        workoutIDs: [UUID],
        step: (inout RunWorkout) throws -> WorkoutLibraryPassSteps.Outcome,
        report: (_ completedCount: Int, _ name: String, _ workout: RunWorkout?, _ isSaved: Bool) -> Void
    ) async -> WorkoutPassTotals {
        var totals = WorkoutPassTotals()
        for (index, workoutID) in workoutIDs.enumerated() {
            if Task.isCancelled { break }

            // Yield so concurrent library operations interleave with a long
            // pass instead of waiting for the whole pass.
            await Task.yield()
            if Task.isCancelled { break }

            guard var workout = try? loadUpgradedWorkout(id: workoutID) else {
                totals.failed += 1
                continue
            }
            let name = workout.displayName
            let outcome: WorkoutLibraryPassSteps.Outcome
            do {
                outcome = try step(&workout)
            } catch is CancellationError {
                break
            } catch {
                totals.failed += 1
                continue
            }
            if outcome == .skipped {
                totals.skipped += 1
                report(index + 1, name, nil, true)
                continue
            }

            var isSaved = true
            do {
                try saveWorkoutFile(workout)
            } catch {
                totals.saveFailures += 1
                isSaved = false
            }
            totals.changed += 1
            report(index + 1, name, workout, isSaved)
        }
        return totals
    }

    // MARK: - Route groups

    /// Read-only organization snapshot of the persisted manifest. Returns
    /// `nil` when no manifest exists (bundled demos).
    public func organizationSnapshot() -> WorkoutLibraryOrganizationSnapshot? {
        guard let manifest = try? store.loadManifest() else {
            return nil
        }
        return WorkoutLibraryOrganizationSnapshot(
            tags: manifest.tags,
            tagAssignments: manifest.tagAssignments,
            smartCollections: manifest.smartCollections,
            routeGroups: manifest.routeGroups,
            routeGroupAssignments: manifest.routeGroupAssignments
        )
    }


    /// Incrementally assigns recently imported workouts to route groups,
    /// matching each only against existing groups' effective representatives.
    ///
    /// The pass is the post-import durability hook: workouts without an
    /// assignment record (the nil marker) are picked up here, and records
    /// produced by the current algorithm version are skipped, so re-running
    /// the pass is idempotent. The manifest is written once at the end of
    /// the pass — a cancelled or crashed pass leaves every one of its
    /// workouts unassigned, and the next pass retries them. The write merges
    /// the pass's route-group output into a re-read manifest snapshot, so
    /// changes committed while the pass was suspended survive it: deletes,
    /// manual decisions (rename, re-pin, merge, deliberate removal), and
    /// groups written by an overlapping pass win over the pass's staler
    /// computation, and a group another writer removed inside the window is
    /// not resurrected. A workout the pass matched into a group merged away
    /// inside the window lands in the surviving merge target; one matched
    /// into a group that emptied out falls back to the backlog marker and
    /// is re-assigned by the next pass. Cancellation
    /// is cooperative (task cancellation is checked between workouts and
    /// inside matching) and surfaces as `CancellationError`.
    public func assignRouteGroups(
        for workoutIDs: [UUID],
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupAssignmentPassResult {
        try Task.checkCancellation()
        let manifest = try loadOrCreateManifest()
        let representativeLoaderSuspension = routeGroupRepresentativeLoaderSuspension

        let (newWorkouts, failed) = try workoutsNeedingRouteGroups(
            workoutIDs, manifest: manifest, policy: policy
        )
        guard !newWorkouts.isEmpty else {
            return RouteGroupAssignmentPassResult(
                groups: manifest.routeGroups,
                assignments: manifest.routeGroupAssignments,
                joinedCount: 0,
                createdCount: 0,
                failedCount: failed
            )
        }

        inFlightRouteGroupAssignmentPassCount += 1
        defer {
            inFlightRouteGroupAssignmentPassCount -= 1
            if inFlightRouteGroupAssignmentPassCount == 0 {
                routeGroupMergeJournal.removeAll()
            }
        }

        let service = RouteGroupingService()
        let result = try await service.assign(
            newWorkouts: newWorkouts,
            existingGroups: manifest.routeGroups,
            policy: policy,
            progress: progress,
            isCancelled: { Task.isCancelled },
            representativeLoader: { [store, representativeLoaderSuspension] workoutID in
                let workout = try Self.readUpgraded(id: workoutID, from: store)
                await representativeLoaderSuspension?()
                return workout
            }
        )

        // The matching pass ran outside actor isolation and may have
        // suspended; other actor work — a delete, a manual route-group
        // mutator, or another overlapping assignment pass — can have
        // committed a newer manifest inside that window. Writing the
        // pre-await copy back would clobber it, so merge the pass's
        // route-group output into a re-read snapshot instead. The re-read
        // group list is the base and the pass's groups are upserted by id,
        // so groups only another writer created survive. For a group the
        // pass saw, the re-read copy's user intent wins — the name, the
        // stored derived name, and the pin (with the pin's summary, a
        // consistent pair) come from it —
        // while the pass's own derived summary is deliberately kept for
        // unpinned groups whose summary nobody changed in the window: it was
        // computed over the same membership, and the reconcile step below
        // repairs it if it points at a non-member. When a writer did change
        // it, the higher-ranked of the two is kept.
        // A record already re-decided at the current version — a deliberate
        // removal's evaluated-nil marker, a merge's moved members, another
        // pass's write — is not overwritten by the pass's staler
        // computation.
        var current = try loadOrCreateManifest()
        let survivingIDs = Set(current.workoutIDs)
        let currentGroupIDs = Set(current.routeGroups.map(\.id))
        let passGroupsByID = Dictionary(
            result.groups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let preAwaitGroupsByID = Dictionary(
            manifest.routeGroups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let preAwaitGroupIDs = Set(preAwaitGroupsByID.keys)
        RouteGroupPassMerge.upsertPassGroups(
            result.groups, passGroupsByID: passGroupsByID, currentGroupIDs: currentGroupIDs,
            preAwaitGroupsByID: preAwaitGroupsByID, into: &current
        )
        let redirectedTargetsBySourceID = RouteGroupPassMerge.applyPassAssignments(
            result.assignments, survivingIDs: survivingIDs, currentGroupIDs: currentGroupIDs,
            preAwaitGroupIDs: preAwaitGroupIDs, policy: policy, mergeJournal: routeGroupMergeJournal,
            into: &current
        )
        RouteGroupPassMerge.adoptRedirectedSummaries(
            redirectedTargetsBySourceID, passGroupsByID: passGroupsByID, into: &current
        )
        RouteGroupPassMerge.reconcileTransplantedRouteGroups(in: &current) { workoutIDs, manifest in
            bestSummary(amongWorkoutIDs: workoutIDs, in: manifest)
        }
        current.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(current)

        return RouteGroupAssignmentPassResult(
            groups: current.routeGroups,
            assignments: current.routeGroupAssignments,
            joinedCount: result.joinedCount,
            createdCount: result.createdCount,
            failedCount: failed
        )
    }

    /// The listed workouts that the pass must assign: in the library and
    /// without a current-version record. Skips workouts that already carry
    /// one, and kept removals; the pass only ever touches the nil-marker
    /// backlog and fresh imports. A snapshot that still needs an upgrade is
    /// skipped too, so no record is written from old data and the workout
    /// stays pending. Counts the workouts not in the library or not
    /// loadable.
    private func workoutsNeedingRouteGroups(
        _ workoutIDs: [UUID], manifest: WorkoutLibraryManifest, policy: RouteGroupingPolicy
    ) throws -> (workouts: [RunWorkout], failed: Int) {
        var failed = 0
        var newWorkouts: [RunWorkout] = []
        for workoutID in workoutIDs {
            if Task.isCancelled { throw CancellationError() }
            guard manifest.workoutIDs.contains(workoutID) else {
                failed += 1
                continue
            }
            if let existing = manifest.routeGroupAssignment(forWorkoutID: workoutID),
               !existing.needsReassignment(atVersion: policy.algorithmVersion) {
                continue
            }
            guard let workout = try? Self.readUpgraded(id: workoutID, from: store) else {
                failed += 1
                continue
            }
            guard !WorkoutLibraryLoadRepair.needsUpgrade(workout) else { continue }
            newWorkouts.append(workout)
        }
        return (newWorkouts, failed)
    }

    /// Backfills route-group assignment for every library workout whose
    /// record is missing or produced by an older algorithm version. A kept
    /// removal stays ungrouped. Before matching, each group's cached
    /// representative facts are recomputed from the representative's
    /// current snapshot, so facts from an older version never reject a
    /// match.
    ///
    /// This is the one-off migration for existing libraries (schema v4 adds
    /// no records on decode); new imports instead go through
    /// `assignRouteGroups(for:)` right after their commit. Idempotent by the
    /// same record-version rule. While a deferred load's upgrades are
    /// pending or running it changes nothing; every route-group pass also
    /// reads workouts upgraded in memory.
    public func backfillRouteGroupAssignments(
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupAssignmentPassResult {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        // Outdated workouts still carry the previous distances. Grouping
        // them now would stamp records of the current algorithm version
        // that are never recomputed, so the backfill waits for the upgrade.
        guard pendingUpgradeIDs.isEmpty, !isUpgradingOutdatedWorkouts else {
            return RouteGroupAssignmentPassResult(
                groups: manifest.routeGroups,
                assignments: manifest.routeGroupAssignments,
                joinedCount: 0,
                createdCount: 0,
                failedCount: 0
            )
        }
        let pendingIDs = manifest.workoutIDs.filter { workoutID in
            manifest.routeGroupAssignment(forWorkoutID: workoutID)?
                .needsReassignment(atVersion: policy.algorithmVersion) ?? true
        }
        if !pendingIDs.isEmpty, refreshRepresentativeSummaries(in: &manifest) {
            try saveMigratedManifest(manifest)
        }
        return try await assignRouteGroups(
            for: pendingIDs,
            policy: policy,
            progress: progress
        )
    }

    /// Recomputes each group's cached representative summary from the
    /// representative's snapshot, keeping the representative and its pin.
    /// A snapshot that still needs an upgrade keeps the cached summary.
    /// Returns whether any summary changed.
    private func refreshRepresentativeSummaries(in manifest: inout WorkoutLibraryManifest) -> Bool {
        var changed = false
        for index in manifest.routeGroups.indices {
            guard let cached = manifest.routeGroups[index].representativeSummary,
                  let workout = try? store.loadWorkout(id: cached.workoutID),
                  !WorkoutLibraryLoadRepair.needsUpgrade(workout)
            else { continue }
            let refreshed = WorkoutRouteGroupSummary(
                workoutID: cached.workoutID,
                startDate: WorkoutLibraryEntry.canonicalStartDate(for: workout),
                facts: RouteGroupingRouteFacts(workout: workout)
            )
            if refreshed != cached {
                manifest.routeGroups[index].representativeSummary = refreshed
                changed = true
            }
        }
        return changed
    }

    /// Recomputes every route group from scratch in one transactional pass.
    ///
    /// Workouts are processed chronologically against effective
    /// representatives — the same greedy rule as incremental assignment.
    /// User names and pinned representatives carry over when the referenced
    /// workout still clusters into a group; deliberate removals are
    /// recomputed. The manifest is replaced with one atomic write only when
    /// the whole pass completes: a cancelled or failed re-cluster leaves the
    /// previous groups untouched.
    public func reclusterRouteGroups(
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupReclusterPassResult {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()

        var workouts: [RunWorkout] = []
        var failed = 0
        for workoutID in manifest.workoutIDs {
            if Task.isCancelled { throw CancellationError() }
            if let workout = try? Self.readUpgraded(id: workoutID, from: store) {
                workouts.append(workout)
            } else {
                failed += 1
            }
        }

        let service = RouteGroupingService()
        let result = try service.recluster(
            workouts: workouts,
            previousGroups: manifest.routeGroups,
            previousAssignments: manifest.routeGroupAssignments,
            policy: policy,
            progress: progress,
            isCancelled: { Task.isCancelled }
        )

        manifest.routeGroups = result.groups
        manifest.routeGroupAssignments = result.assignments
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
        routeGroupMergeJournal.removeAll()

        return RouteGroupReclusterPassResult(
            groups: manifest.routeGroups,
            assignments: manifest.routeGroupAssignments,
            workoutCount: workouts.count,
            failedCount: failed
        )
    }

    /// Renames a route group. `nil` returns the group to its derived
    /// default name.
    public func renameRouteGroup(id: UUID, name: String?) throws {
        var manifest = try loadOrCreateManifest()
        try WorkoutLibraryManifestEdits.renameRouteGroup(id: id, name: name, in: &manifest)
        try saveMigratedManifest(manifest)
    }

    /// Merges one route group into another. Members move to the target
    /// group; the target keeps its own name and pin, and its derived
    /// representative only changes when the source's outranks it.
    public func mergeRouteGroups(sourceID: UUID, into targetID: UUID) throws {
        var manifest = try loadOrCreateManifest()
        try WorkoutLibraryManifestEdits.mergeRouteGroups(sourceID: sourceID, into: targetID, in: &manifest)
        try saveMigratedManifest(manifest)
        if inFlightRouteGroupAssignmentPassCount > 0 {
            routeGroupMergeJournal[sourceID] = targetID
        }
    }

    /// Removes one workout from its route group. The workout's record keeps
    /// a `nil` group ID — evaluated and deliberately ungrouped — so no later
    /// incremental pass silently re-adds it (only a full re-cluster
    /// recomputes removals). An emptied group is removed.
    public func removeWorkoutFromRouteGroup(workoutID: UUID) throws {
        var manifest = try loadOrCreateManifest()
        let changed = WorkoutLibraryManifestEdits.removeWorkoutFromRouteGroup(
            workoutID: workoutID,
            in: &manifest
        ) { workoutIDs, manifest in
            bestSummary(amongWorkoutIDs: workoutIDs, in: manifest)
        }
        guard changed else { return }
        try saveMigratedManifest(manifest)
    }

    /// Pins one member as the group's representative. The pin overrides the
    /// derived rule until a re-cluster whose recomputed groups no longer
    /// contain the pinned workout.
    public func pinRouteGroupRepresentative(groupID: UUID, workoutID: UUID) throws {
        var manifest = try loadOrCreateManifest()
        guard let groupIndex = manifest.routeGroups.firstIndex(where: { $0.id == groupID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(groupID)
        }
        guard manifest.routeGroupID(forWorkoutID: workoutID) == groupID else {
            throw WorkoutLibraryStoreError.invalidRouteGroup(
                coreLocalized("Only a member of the route can be its representative.")
            )
        }
        guard let workout = try? Self.readUpgraded(id: workoutID, from: store) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = workoutID
        manifest.routeGroups[groupIndex].representativeSummary = WorkoutRouteGroupSummary(
            workoutID: workoutID,
            startDate: WorkoutLibraryEntry.canonicalStartDate(for: workout),
            facts: RouteGroupingRouteFacts(workout: workout)
        )
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    /// Derives the best representative summary among the given member IDs by
    /// loading their snapshots. Returns `nil` when none can be loaded.
    private func bestSummary(
        amongWorkoutIDs workoutIDs: [UUID],
        in manifest: WorkoutLibraryManifest
    ) -> WorkoutRouteGroupSummary? {
        var best: WorkoutRouteGroupSummary?
        for workoutID in workoutIDs {
            guard let workout = try? Self.readUpgraded(id: workoutID, from: store) else { continue }
            let summary = WorkoutRouteGroupSummary(
                workoutID: workoutID,
                startDate: WorkoutLibraryEntry.canonicalStartDate(for: workout),
                facts: RouteGroupingRouteFacts(workout: workout)
            )
            if best == nil || summary.ranksAbove(best!) {
                best = summary
            }
        }
        return best
    }

    // MARK: - Favourites

    /// Set or clear the favourite marker for a library workout.
    ///
    /// Idempotent for repeated same-value requests. Persists one atomic
    /// manifest update. Does not rewrite workout snapshots.
    public func setFavorite(_ isFavorite: Bool, workoutID: UUID) throws {
        try Task.checkCancellation()
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
            }
            throw error
        }

        guard manifest.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        let currentlyFavorite = manifest.favoriteWorkoutIDs.contains(workoutID)
        if currentlyFavorite == isFavorite {
            return
        }

        if isFavorite {
            manifest.favoriteWorkoutIDs.insert(workoutID)
        } else {
            manifest.favoriteWorkoutIDs.remove(workoutID)
        }
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    // MARK: - Metadata

    /// Update only editable name/notes for a library workout.
    ///
    /// Sequence: validate membership → normalize metadata → load snapshot →
    /// save snapshot atomically → return updated workout. Does not rerun
    /// normalization or analysis.
    public func updateWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?,
        policy: WorkoutMetadataEditingPolicy = .default
    ) throws -> RunWorkout {
        try Task.checkCancellation()
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
            }
            throw error
        }

        guard manifest.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        let normalized: WorkoutMetadataEditingPolicy.NormalizedMetadata
        do {
            normalized = try policy.normalize(name: name, notes: notes)
        } catch let error as WorkoutMetadataEditingPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidMetadata(error.localizedDescription)
        }

        var workout = try loadUpgradedWorkout(id: workoutID)
        if workout.metadata.name == normalized.name, workout.metadata.notes == normalized.notes {
            return workout
        }

        workout.metadata.name = normalized.name
        workout.metadata.notes = normalized.notes
        try saveWorkoutFile(workout)
        return workout
    }

    // MARK: - Tags

    /// Create a user-defined tag and persist one atomic manifest update.
    public func createTag(
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy = .default
    ) throws -> WorkoutTag {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let tag = try WorkoutLibraryManifestEdits.createTag(
            name: name, color: color, policy: policy, in: &manifest
        )
        try saveMigratedManifest(manifest)
        return tag
    }

    /// Rename and/or recolor a tag. ID is stable. Idempotent for equivalent values.
    public func updateTag(
        id: UUID,
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy = .default
    ) throws -> WorkoutTag {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let (tag, changed) = try WorkoutLibraryManifestEdits.updateTag(
            id: id, name: name, color: color, policy: policy, in: &manifest
        )
        if changed {
            try saveMigratedManifest(manifest)
        }
        return tag
    }

    /// Delete a tag, removing assignments and saved-collection tag references.
    public func deleteTag(id: UUID) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        try WorkoutLibraryManifestEdits.deleteTag(id: id, in: &manifest)
        try saveMigratedManifest(manifest)
    }

    /// Reorder tag definitions. `orderedIDs` must be a permutation of existing tag IDs.
    public func reorderTags(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        if try WorkoutLibraryManifestEdits.reorderTags(orderedIDs, in: &manifest) {
            try saveMigratedManifest(manifest)
        }
    }

    // MARK: - Tag assignments

    /// Replace the complete tag set for one library workout.
    public func setTags(
        _ tagIDs: Set<UUID>,
        forWorkoutID workoutID: UUID,
        policy: WorkoutTagPolicy = .default
    ) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        if try WorkoutLibraryManifestEdits.setTags(
            tagIDs, forWorkoutID: workoutID, policy: policy, in: &manifest
        ) {
            try saveMigratedManifest(manifest)
        }
    }

    /// Bulk add/remove tags across many workouts in one atomic manifest write.
    public func updateTags(
        workoutIDs: Set<UUID>,
        addTagIDs: Set<UUID>,
        removeTagIDs: Set<UUID>,
        policy: WorkoutTagPolicy = .default
    ) throws {
        try Task.checkCancellation()
        if workoutIDs.isEmpty || (addTagIDs.isEmpty && removeTagIDs.isEmpty) {
            return
        }

        var manifest = try loadOrCreateManifest()
        if try WorkoutLibraryManifestEdits.updateTags(
            workoutIDs: workoutIDs,
            addTagIDs: addTagIDs,
            removeTagIDs: removeTagIDs,
            policy: policy,
            in: &manifest
        ) {
            try saveMigratedManifest(manifest)
        }
    }

    // MARK: - Smart collections

    public func createSmartCollection(
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let collection = try WorkoutLibraryManifestEdits.createSmartCollection(
            name: name, query: query, policy: policy, in: &manifest
        )
        try saveMigratedManifest(manifest)
        return collection
    }

    public func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let (collection, changed) = try WorkoutLibraryManifestEdits.updateSmartCollection(
            id: id, name: name, query: query, policy: policy, in: &manifest
        )
        if changed {
            try saveMigratedManifest(manifest)
        }
        return collection
    }

    public func deleteSmartCollection(id: UUID) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        try WorkoutLibraryManifestEdits.deleteSmartCollection(id: id, in: &manifest)
        try saveMigratedManifest(manifest)
    }

    public func reorderSmartCollections(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        if try WorkoutLibraryManifestEdits.reorderSmartCollections(orderedIDs, in: &manifest) {
            try saveMigratedManifest(manifest)
        }
    }

    // MARK: - Private helpers

    private func loadOrCreateManifest() throws -> WorkoutLibraryManifest {
        var manifest: WorkoutLibraryManifest
        do {
            manifest = try store.loadManifest()
        } catch let error as WorkoutLibraryError {
            if case .manifestMissing = error {
                manifest = WorkoutLibraryManifest()
            } else {
                throw error
            }
        }
        // Mutations operate on the same repaired shape that loadLibrary
        // publishes. This prevents malformed duplicate IDs from reaching the
        // reorder dictionaries and keeps dangling organisation references from
        // being carried into a later write.
        manifest.migrateToCurrentVersionIfNeeded()
        return manifest
    }

    /// Brings an edited manifest to the current version and writes it.
    private func saveMigratedManifest(_ manifest: WorkoutLibraryManifest) throws {
        var manifest = manifest
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }
}
