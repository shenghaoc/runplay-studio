import Foundation

/// Errors specific to actor-level library operations.
public enum WorkoutLibraryStoreError: Error, LocalizedError, Equatable {
    /// The workout ID is already in the library.
    case duplicateWorkoutID(UUID)
    /// The workout ID is not in the library.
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
    /// A full re-cluster could not read some library workouts.
    case reclusterUnreadableWorkouts(Int)

    public var errorDescription: String? {
        switch self {
        case .duplicateWorkoutID(let id):
            return coreLocalized("Workout \(id.uuidString) already exists in the library")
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
        case .reclusterUnreadableWorkouts(let count):
            return coreLocalized("Re-clustering needs every workout; \(count) could not be read.")
        }
    }
}

/// Actor that provides high-level transactional workout library operations.
///
/// Every write to the library is serialized through this actor: it reads the
/// state, edits the value, and saves it in one transaction.
/// The underlying store is never accessed directly from outside.
public actor WorkoutLibraryStoreActor {

    private let store: SwiftDataWorkoutLibraryStore

    /// Deterministic test seam for the representative loader used by
    /// `assignRouteGroups`: when non-`nil`, awaited inside the loader after
    /// each representative snapshot load, opening the pass's suspension
    /// window so tests can interleave other actor work (a delete) before
    /// the write. Production never sets it; internal so it is not
    /// part of the public API.
    private var routeGroupRepresentativeLoaderSuspension: (@Sendable () async -> Void)?

    /// Route-group merges committed while at least one `assignRouteGroups`
    /// pass is suspended, as merged-away source ID → merge target ID.
    ///
    /// The library records only a merge's end state, which cannot be told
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

    /// Number of `assignRouteGroups` passes between their pre-await
    /// read and their final write; gates `routeGroupMergeJournal`.
    private var inFlightRouteGroupAssignmentPassCount = 0

    /// Installs the representative-loader suspension test seam. Internal
    /// test access to the stored property above; production never calls it.
    func setRouteGroupRepresentativeLoaderSuspension(_ hook: (@Sendable () async -> Void)?) {
        routeGroupRepresentativeLoaderSuspension = hook
    }

    public init(store: SwiftDataWorkoutLibraryStore) {
        self.store = store
    }

    // MARK: - Load Library

    /// Load the library's state and the summary of every run.
    ///
    /// Reads no route: a run whose data is missing or damaged is listed like
    /// any other, and `loadWorkout(id:)` reports it when it is opened.
    public func loadLibrary() -> WorkoutLibraryLoadResult {
        let library: SwiftDataWorkoutLibraryStore.Library
        do {
            guard let stored = try store.loadLibrary() else { return .demos(errorMessage: nil) }
            library = stored
        } catch {
            return .demos(errorMessage: coreLocalized("Failed to load library: \(error.localizedDescription)"))
        }
        let state = library.state
        // An empty library shows demos, but keeps its tags and collections.
        guard !state.workoutIDs.isEmpty else {
            return .demos(
                errorMessage: nil,
                organization: WorkoutLibraryOrganizationSnapshot(state),
                libraryExists: true
            )
        }
        let selectedWorkoutID = state.selectedWorkoutID.flatMap { selectedID in
            state.workoutIDs.contains(selectedID) ? selectedID : nil
        } ?? state.workoutIDs.first
        let warning = library.damagedRunIDs.isEmpty
            ? nil
            : coreLocalized(
                "Some details of these runs could not be read:\n\(library.damagedRunIDs.map(\.uuidString).joined(separator: "\n"))"
            )
        return .workouts(
            library.summaries,
            selectedWorkoutID: selectedWorkoutID,
            favoriteWorkoutIDs: state.favoriteWorkoutIDs,
            organization: WorkoutLibraryOrganizationSnapshot(state),
            warning: warning
        )
    }

    // MARK: - Start Fresh

    /// A folder for `startFresh(movingOldLibraryTo:)` that does not exist yet.
    public nonisolated func unusedFolderForOldLibrary() -> URL {
        store.unusedFolderForOldLibrary()
    }

    /// Recover from a library that could not be loaded: load it once more,
    /// and if that fails too, move its files into the new folder `folder` and
    /// load the empty library that takes its place. No file is deleted.
    ///
    /// - Throws: `WorkoutLibraryError` when the files could not be moved. The
    ///   library is then where it was.
    public func startFresh(movingOldLibraryTo folder: URL) throws -> WorkoutLibraryLoadResult {
        let retried = loadLibrary()
        guard case .demos(.some, _, libraryExists: false) = retried else { return retried }
        try store.moveAside(to: folder)
        return loadLibrary()
    }

    // MARK: - Full Workouts

    /// Reads the run outside the actor: opening a workout does not wait for a
    /// library pass.
    public nonisolated func loadWorkout(id: UUID) async throws -> RunWorkout {
        try store.loadWorkout(id: id)
    }

    public nonisolated func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        let store = store
        // Each workout is read once; an ID listed twice gets the same workout at
        // both positions.
        var seen = Set<UUID>()
        let distinct = ids.filter { seen.insert($0).inserted }
        let read = await Self.decodeConcurrently(distinct, taskName: "readWorkout") {
            try Task.checkCancellation()
            return try store.loadWorkout(id: $0)
        }
        return try ids.map { id in
            guard let result = read[id] else { throw WorkoutLibraryError.workoutMissing(id) }
            return try result.get()
        }
    }

    /// Read `ids` with a few reads in flight. Each read is a child task named
    /// `taskName`, which is how Instruments labels it.
    private nonisolated static func decodeConcurrently<Value: Sendable>(
        _ ids: [UUID],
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
            for _ in 0..<max(1, min(8, ProcessInfo.processInfo.activeProcessorCount)) {
                addNext()
            }
            while let (id, result) = await group.next() {
                decoded[id] = result
                addNext()
            }
            return decoded
        }
    }

    // MARK: - Add Workout

    /// Add a workout at the end of the library in one save. A workout that is
    /// already in the library is left as it is.
    public func addWorkout(_ workout: RunWorkout, select: Bool) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        guard !state.workoutIDs.contains(workout.id) else { return }
        state.workoutIDs.append(workout.id)
        if select {
            state.selectedWorkoutID = workout.id
        }
        try store.save(state, writing: [workout])
    }

    // MARK: - Delete Workout

    /// Delete a workout with everything that refers to it, in one save.
    @discardableResult
    public func deleteWorkout(id: UUID, newSelectedID: UUID?) throws -> DeleteResult {
        // A workout that is not in the library is a bundled demo.
        guard var state = try store.loadState(), state.workoutIDs.contains(id) else {
            return .notInLibrary
        }

        let wasSelected = state.selectedWorkoutID == id
        state.workoutIDs.removeAll { $0 == id }
        state.favoriteWorkoutIDs.remove(id)
        state.removeTagAssignment(forWorkoutID: id)
        WorkoutLibraryStateEdits.removeDeletedWorkoutFromRouteGroup(id: id, in: &state) { workoutIDs, _ in
            bestSummary(amongWorkoutIDs: workoutIDs)
        }
        if wasSelected {
            state.selectedWorkoutID = newSelectedID
        }
        try store.save(state)
        return wasSelected ? .deletedSelected : .deletedNonSelected
    }

    // MARK: - Selection

    /// Persist the selected workout ID.
    ///
    /// Selection writes run one at a time. The actor does not promise the order
    /// of writes that wait together.
    ///
    /// Without a library (bundled demos only) this does nothing, because demos
    /// are intentionally not in the user library.
    public func setSelectedWorkoutID(_ id: UUID?) throws {
        try store.saveSelection(id)
    }

    // MARK: - Batch Import

    private struct ActiveBatch {
        let token: WorkoutLibraryBatchToken
        /// Library IDs at batch start; commit checks the stored state again.
        let knownLibraryIDs: Set<UUID>
        /// The staged runs in stage order, without their routes.
        var summaries: [WorkoutSummary] = []
        /// Membership in `summaries`, for duplicate detection.
        var stagedIDs: Set<UUID> = []
        /// Encoded runs that are not in the store yet.
        var unsavedPayloads: [SwiftDataWorkoutLibraryStore.EncodedWorkout] = []
        var unsavedByteCount = 0
    }

    /// Staged runs are written to the store when this much is waiting, which
    /// bounds the memory of a batch by one group and not by its run count.
    private static let stagedGroupByteLimit = 4_000_000

    private var activeBatch: ActiveBatch?

    /// Remove what an interrupted batch import left in the store. The app
    /// calls it at launch; it does nothing while a batch is active.
    public func recoverStaleState() {
        guard activeBatch == nil else { return }
        try? store.deleteUnlistedPayloads()
    }

    /// Begin a staged batch import transaction.
    public func beginBatchImport() throws -> WorkoutLibraryBatchToken {
        try Task.checkCancellation()
        if activeBatch != nil {
            throw WorkoutLibraryError.writeFailed(coreLocalized("A batch import is already in progress"))
        }
        let token = WorkoutLibraryBatchToken()
        activeBatch = ActiveBatch(token: token, knownLibraryIDs: Set(try store.loadState()?.workoutIDs ?? []))
        return token
    }

    /// Stage a normalized workout. The library does not list it until the
    /// batch commits.
    public func stageWorkout(_ workout: RunWorkout, in batch: WorkoutLibraryBatchToken) throws {
        try Task.checkCancellation()
        guard var active = activeBatch, active.token == batch else {
            throw WorkoutLibraryError.writeFailed(coreLocalized("Invalid or inactive batch token"))
        }
        // Reject duplicate IDs within the batch and against the library IDs
        // captured at beginBatchImport. commitBatchImport checks the stored
        // state again.
        if active.stagedIDs.contains(workout.id) || active.knownLibraryIDs.contains(workout.id) {
            throw WorkoutLibraryStoreError.duplicateWorkoutID(workout.id)
        }

        let payload = try SwiftDataWorkoutLibraryStore.EncodedWorkout(workout)
        active.unsavedPayloads.append(payload)
        active.unsavedByteCount += payload.data.count
        if active.unsavedByteCount >= Self.stagedGroupByteLimit {
            try store.savePayloads(active.unsavedPayloads)
            active.unsavedPayloads = []
            active.unsavedByteCount = 0
        }
        active.summaries.append(WorkoutSummary(workout))
        active.stagedIDs.insert(workout.id)
        activeBatch = active
    }

    /// List every staged workout of this batch in one save.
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
        guard !active.summaries.isEmpty else {
            activeBatch = nil
            return []
        }

        do {
            var state = try loadOrCreateState()
            let stagedIDs = active.summaries.map(\.id)
            if let duplicate = state.workoutIDs.first(where: active.stagedIDs.contains) {
                throw WorkoutLibraryStoreError.duplicateWorkoutID(duplicate)
            }
            state.workoutIDs.append(contentsOf: stagedIDs)
            if let selectedWorkoutID, state.workoutIDs.contains(selectedWorkoutID) {
                state.selectedWorkoutID = selectedWorkoutID
            }
            try store.save(state, summaries: active.summaries, payloads: active.unsavedPayloads)
            activeBatch = nil
            return stagedIDs
        } catch {
            discard(active)
            throw error
        }
    }

    /// Discard a batch without modifying the library.
    public func rollbackBatchImport(_ batch: WorkoutLibraryBatchToken) {
        guard let active = activeBatch, active.token == batch else { return }
        discard(active)
    }

    /// Whatever cannot be deleted now is deleted at the next launch.
    private func discard(_ batch: ActiveBatch) {
        activeBatch = nil
        try? store.deleteUnlistedPayloads(among: batch.stagedIDs)
    }

    /// Whether a batch import is currently active.
    public var hasActiveBatch: Bool {
        activeBatch != nil
    }

    // MARK: - Personal records backfill

    /// Compute and persist personal-record windows for every library workout
    /// without stored windows.
    ///
    /// Analysis already writes records, so workouts with a non-`nil`
    /// `personalRecords` value are skipped and the pass is idempotent.
    /// Progress is cooperative: the calling task's cancellation is checked
    /// before every workout and again inside each detection, and either one
    /// ends the pass early and returns the partial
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
        let workoutIDs = (try? store.loadState())?.workoutIDs ?? []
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

    // MARK: - DEM elevation

    /// Correct and persist the elevation of every library workout a pass with
    /// `source` could change (`DEMElevationCorrection.shouldRecorrect(with:)`):
    /// never-corrected workouts with a route, those corrected from another tile set, and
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
        let workoutIDs = (try? store.loadState())?.workoutIDs ?? []
        let tileSet = source.tileSet
        var correctedCount = 0
        var keptRecordedCount = 0
        let totals = await runWorkoutPass(
            workoutIDs: workoutIDs,
            step: {
                try WorkoutLibraryPassSteps.demElevation(
                    &$0, source: source, tileSet: tileSet, corrector: corrector
                )
            },
            report: { completed, name, workout, isSaved in
                // Only saved runs count here: after a failed save the library
                // still holds the old elevation. An applied correction can
                // leave every point as recorded: barometric altitude outranks
                // the tile samples.
                if let workout, isSaved {
                    if (workout.demElevationCorrection?.coverage.appliedPointCount ?? 0) == 0 {
                        keptRecordedCount += 1
                    } else {
                        correctedCount += 1
                    }
                }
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
            correctedCount: correctedCount,
            keptRecordedCount: keptRecordedCount,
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
        try store.saveWorkout(workout)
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
        try store.saveWorkout(workout)
        return workout
    }

    /// Load a listed workout, as the per-workout edits do.
    private func loadLibraryWorkout(_ workoutID: UUID) throws -> RunWorkout {
        try Task.checkCancellation()
        guard try store.lists(workoutID: workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }
        return try store.loadWorkout(id: workoutID)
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
    /// save. The loop yields between workouts so other library
    /// operations are never starved. `report` receives the completed count,
    /// the workout's display name, the changed workout (`nil` when the step
    /// skipped it), and whether that workout was saved.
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

            guard var workout = try? store.loadWorkout(id: workoutID) else {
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
                try store.saveWorkout(workout)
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

    /// Read-only organization snapshot of the library, or `nil` without a
    /// library (bundled demos).
    public func organizationSnapshot() -> WorkoutLibraryOrganizationSnapshot? {
        (try? store.loadState()).flatMap { $0 }.map(WorkoutLibraryOrganizationSnapshot.init)
    }

    /// Incrementally assigns recently imported workouts to route groups,
    /// matching each only against existing groups' effective representatives.
    ///
    /// The pass is the post-import durability hook: workouts without an
    /// assignment record (the nil marker) are picked up here, and workouts
    /// that already have a record are skipped, so re-running the pass is
    /// idempotent. The library is written once at the end of
    /// the pass — a cancelled or crashed pass leaves every one of its
    /// workouts unassigned, and the next pass retries them. The write merges
    /// the pass's route-group output into the re-read state, so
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
        let state = try loadOrCreateState()
        let representativeLoaderSuspension = routeGroupRepresentativeLoaderSuspension

        let (newWorkouts, failed) = try workoutsNeedingRouteGroups(
            workoutIDs, state: state
        )
        guard !newWorkouts.isEmpty else {
            return RouteGroupAssignmentPassResult(
                groups: state.routeGroups,
                assignments: state.routeGroupAssignments,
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
            existingGroups: state.routeGroups,
            policy: policy,
            progress: progress,
            isCancelled: { Task.isCancelled },
            representativeLoader: { [store, representativeLoaderSuspension] workoutID in
                let workout = try store.loadWorkout(id: workoutID)
                await representativeLoaderSuspension?()
                return workout
            }
        )

        // The matching pass ran outside actor isolation and may have
        // suspended; other actor work — a delete, a manual route-group
        // mutator, or another overlapping assignment pass — can have
        // committed a newer state inside that window. Writing the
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
        // A record another writer already committed — a deliberate removal's
        // evaluated-nil marker, a merge's moved members, another pass's
        // write — is not overwritten by the pass's staler computation.
        var current = try loadOrCreateState()
        let survivingIDs = Set(current.workoutIDs)
        let currentGroupIDs = Set(current.routeGroups.map(\.id))
        let passGroupsByID = Dictionary(
            result.groups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let preAwaitGroupsByID = Dictionary(
            state.routeGroups.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let preAwaitGroupIDs = Set(preAwaitGroupsByID.keys)
        RouteGroupPassMerge.upsertPassGroups(
            result.groups, passGroupsByID: passGroupsByID, currentGroupIDs: currentGroupIDs,
            preAwaitGroupsByID: preAwaitGroupsByID, into: &current
        )
        let redirectedTargetsBySourceID = RouteGroupPassMerge.applyPassAssignments(
            result.assignments, survivingIDs: survivingIDs, currentGroupIDs: currentGroupIDs,
            preAwaitGroupIDs: preAwaitGroupIDs, mergeJournal: routeGroupMergeJournal,
            into: &current
        )
        RouteGroupPassMerge.adoptRedirectedSummaries(
            redirectedTargetsBySourceID, passGroupsByID: passGroupsByID, into: &current
        )
        RouteGroupPassMerge.reconcileTransplantedRouteGroups(in: &current) { workoutIDs, _ in
            bestSummary(amongWorkoutIDs: workoutIDs)
        }
        current.settleRouteGroups()
        try store.save(current)

        return RouteGroupAssignmentPassResult(
            groups: current.routeGroups,
            assignments: current.routeGroupAssignments,
            joinedCount: result.joinedCount,
            createdCount: result.createdCount,
            failedCount: failed
        )
    }

    /// The listed workouts that the pass must assign: in the library and
    /// without an assignment record. Skips workouts that already carry one,
    /// including deliberate removals; the pass only ever touches the
    /// nil-marker backlog and fresh imports. Counts the workouts not in the
    /// library or not loadable.
    private func workoutsNeedingRouteGroups(
        _ workoutIDs: [UUID], state: WorkoutLibraryState
    ) throws -> (workouts: [RunWorkout], failed: Int) {
        var failed = 0
        var newWorkouts: [RunWorkout] = []
        for workoutID in workoutIDs {
            if Task.isCancelled { throw CancellationError() }
            guard state.workoutIDs.contains(workoutID) else {
                failed += 1
                continue
            }
            if state.routeGroupAssignment(forWorkoutID: workoutID) != nil {
                continue
            }
            guard let workout = try? store.loadWorkout(id: workoutID) else {
                failed += 1
                continue
            }
            newWorkouts.append(workout)
        }
        return (newWorkouts, failed)
    }

    /// Backfills route-group assignment for every library workout with no
    /// assignment record. A deliberate removal keeps its record and stays
    /// ungrouped. Before matching, each group's cached representative facts
    /// are recomputed from the representative's current snapshot.
    ///
    /// New imports go through `assignRouteGroups(for:)` right after their
    /// commit. Idempotent because a present record is never assigned again.
    public func backfillRouteGroupAssignments(
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupAssignmentPassResult {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        let pendingIDs = state.workoutIDs.filter { workoutID in
            state.routeGroupAssignment(forWorkoutID: workoutID) == nil
        }
        if !pendingIDs.isEmpty, refreshRepresentativeSummaries(in: &state) {
            try store.save(state)
        }
        return try await assignRouteGroups(
            for: pendingIDs,
            policy: policy,
            progress: progress
        )
    }

    /// Recomputes each group's cached representative summary from the
    /// representative's snapshot, keeping the representative and its pin.
    /// Returns whether any summary changed.
    private func refreshRepresentativeSummaries(in state: inout WorkoutLibraryState) -> Bool {
        var changed = false
        for index in state.routeGroups.indices {
            guard let cached = state.routeGroups[index].representativeSummary,
                  let workout = try? store.loadWorkout(id: cached.workoutID)
            else { continue }
            let refreshed = WorkoutRouteGroupSummary(
                workoutID: cached.workoutID,
                startDate: WorkoutLibraryEntry.canonicalStartDate(for: workout),
                facts: RouteGroupingRouteFacts(workout: workout)
            )
            if refreshed != cached {
                state.routeGroups[index].representativeSummary = refreshed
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
    /// recomputed. The groups are replaced in one save only when
    /// the whole pass completes: a cancelled or failed re-cluster leaves the
    /// previous groups untouched.
    public func reclusterRouteGroups(
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupReclusterPassResult {
        try Task.checkCancellation()
        var state = try loadOrCreateState()

        var workouts: [RunWorkout] = []
        var unreadable = 0
        for workoutID in state.workoutIDs {
            if Task.isCancelled { throw CancellationError() }
            do {
                workouts.append(try store.loadWorkout(id: workoutID))
            } catch {
                unreadable += 1
            }
        }
        guard unreadable == 0 else {
            throw WorkoutLibraryStoreError.reclusterUnreadableWorkouts(unreadable)
        }

        let service = RouteGroupingService()
        let result = try service.recluster(
            workouts: workouts,
            previousGroups: state.routeGroups,
            previousAssignments: state.routeGroupAssignments,
            policy: policy,
            progress: progress,
            isCancelled: { Task.isCancelled }
        )

        state.routeGroups = result.groups
        state.routeGroupAssignments = result.assignments
        state.settleRouteGroups()
        try store.save(state)
        routeGroupMergeJournal.removeAll()

        return RouteGroupReclusterPassResult(
            groups: state.routeGroups,
            assignments: state.routeGroupAssignments,
            workoutCount: workouts.count,
            failedCount: 0
        )
    }

    /// Renames a route group. `nil` returns the group to its derived
    /// default name.
    public func renameRouteGroup(id: UUID, name: String?) throws {
        var state = try loadOrCreateState()
        try WorkoutLibraryStateEdits.renameRouteGroup(id: id, name: name, in: &state)
        try store.save(state)
    }

    /// Merges one route group into another. Members move to the target
    /// group; the target keeps its own name and pin, and its derived
    /// representative only changes when the source's outranks it.
    public func mergeRouteGroups(sourceID: UUID, into targetID: UUID) throws {
        var state = try loadOrCreateState()
        try WorkoutLibraryStateEdits.mergeRouteGroups(sourceID: sourceID, into: targetID, in: &state)
        try store.save(state)
        if inFlightRouteGroupAssignmentPassCount > 0 {
            routeGroupMergeJournal[sourceID] = targetID
        }
    }

    /// Removes one workout from its route group. The workout's record keeps
    /// a `nil` group ID — evaluated and deliberately ungrouped — so no later
    /// incremental pass silently re-adds it (only a full re-cluster
    /// recomputes removals). An emptied group is removed.
    public func removeWorkoutFromRouteGroup(workoutID: UUID) throws {
        var state = try loadOrCreateState()
        let changed = WorkoutLibraryStateEdits.removeWorkoutFromRouteGroup(
            workoutID: workoutID,
            in: &state
        ) { workoutIDs, _ in
            bestSummary(amongWorkoutIDs: workoutIDs)
        }
        guard changed else { return }
        try store.save(state)
    }

    /// Pins one member as the group's representative. The pin overrides the
    /// derived rule while the pinned workout stays in the group; a merge into
    /// another group or a re-cluster can drop it.
    public func pinRouteGroupRepresentative(groupID: UUID, workoutID: UUID) throws {
        var state = try loadOrCreateState()
        guard let groupIndex = state.routeGroups.firstIndex(where: { $0.id == groupID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(groupID)
        }
        guard state.routeGroupID(forWorkoutID: workoutID) == groupID else {
            throw WorkoutLibraryStoreError.invalidRouteGroup(
                coreLocalized("Only a member of the route can be its representative.")
            )
        }
        guard let workout = try? store.loadWorkout(id: workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        state.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = workoutID
        state.routeGroups[groupIndex].representativeSummary = WorkoutRouteGroupSummary(
            workoutID: workoutID,
            startDate: WorkoutLibraryEntry.canonicalStartDate(for: workout),
            facts: RouteGroupingRouteFacts(workout: workout)
        )
        try store.save(state)
    }

    /// Derives the best representative summary among the given member IDs by
    /// loading their snapshots. Returns `nil` when none can be loaded.
    private func bestSummary(
        amongWorkoutIDs workoutIDs: [UUID]
    ) -> WorkoutRouteGroupSummary? {
        var best: WorkoutRouteGroupSummary?
        for workoutID in workoutIDs {
            guard let workout = try? store.loadWorkout(id: workoutID) else { continue }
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
    /// Idempotent for repeated same-value requests. Does not rewrite the
    /// workout.
    public func setFavorite(_ isFavorite: Bool, workoutID: UUID) throws {
        try Task.checkCancellation()
        try store.saveFavorite(isFavorite, workoutID: workoutID)
    }

    // MARK: - Metadata

    /// Update only editable name/notes for a library workout.
    ///
    /// Sequence: load the listed workout → normalize the text that differs →
    /// save it → return the updated workout. Does not rerun
    /// normalization or analysis.
    ///
    /// A text that does not differ is not checked: an imported name over the
    /// limit must not stop an edit of the notes.
    ///
    /// A `nil` policy saves the text as it is. Undo needs that: an imported
    /// name can be longer than the policy lets a user type.
    public func updateWorkoutMetadata(
        workoutID: UUID,
        name: String?,
        notes: String?,
        policy: WorkoutMetadataEditingPolicy? = .default
    ) throws -> RunWorkout {
        try Task.checkCancellation()
        guard try store.lists(workoutID: workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        var workout = try store.loadWorkout(id: workoutID)
        let held = workout.metadata
        var name = name
        var notes = notes
        do {
            if name != held.name, let policy { name = try policy.normalize(name: name, notes: nil).name }
            if notes != held.notes, let policy { notes = try policy.normalize(name: nil, notes: notes).notes }
        } catch let error as WorkoutMetadataEditingPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidMetadata(error.localizedDescription)
        }

        if held.name == name, held.notes == notes {
            return workout
        }

        workout.metadata.name = name
        workout.metadata.notes = notes
        try store.saveWorkout(workout)
        return workout
    }

    // MARK: - Tags

    /// Create a user-defined tag.
    public func createTag(
        name: String,
        color: WorkoutTagColor,
        policy: WorkoutTagPolicy = .default
    ) throws -> WorkoutTag {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        let tag = try WorkoutLibraryStateEdits.createTag(
            name: name, color: color, policy: policy, in: &state
        )
        try store.save(state)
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
        var state = try loadOrCreateState()
        let (tag, changed) = try WorkoutLibraryStateEdits.updateTag(
            id: id, name: name, color: color, policy: policy, in: &state
        )
        if changed {
            try store.save(state)
        }
        return tag
    }

    /// Delete a tag, removing assignments and saved-collection tag references.
    public func deleteTag(id: UUID) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        try WorkoutLibraryStateEdits.deleteTag(id: id, in: &state)
        try store.save(state)
    }

    /// Reorder tag definitions. `orderedIDs` must be a permutation of existing tag IDs.
    public func reorderTags(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        if try WorkoutLibraryStateEdits.reorderTags(orderedIDs, in: &state) {
            try store.save(state)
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
        var state = try loadOrCreateState()
        if try WorkoutLibraryStateEdits.setTags(
            tagIDs, forWorkoutID: workoutID, policy: policy, in: &state
        ) {
            try store.save(state)
        }
    }

    /// Replace the tag sets of several library workouts in one save.
    public func setTags(
        _ tagIDsByWorkoutID: [UUID: Set<UUID>],
        policy: WorkoutTagPolicy = .default
    ) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        var changed = false
        for (workoutID, tagIDs) in tagIDsByWorkoutID
        where try WorkoutLibraryStateEdits.setTags(tagIDs, forWorkoutID: workoutID, policy: policy, in: &state) {
            changed = true
        }
        if changed {
            try store.save(state)
        }
    }

    /// Bulk add/remove tags across many workouts in one save.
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

        var state = try loadOrCreateState()
        if try WorkoutLibraryStateEdits.updateTags(
            workoutIDs: workoutIDs,
            addTagIDs: addTagIDs,
            removeTagIDs: removeTagIDs,
            policy: policy,
            in: &state
        ) {
            try store.save(state)
        }
    }

    // MARK: - Smart collections

    public func createSmartCollection(
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        let collection = try WorkoutLibraryStateEdits.createSmartCollection(
            name: name, query: query, policy: policy, in: &state
        )
        try store.save(state)
        return collection
    }

    public func updateSmartCollection(
        id: UUID,
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        let (collection, changed) = try WorkoutLibraryStateEdits.updateSmartCollection(
            id: id, name: name, query: query, policy: policy, in: &state
        )
        if changed {
            try store.save(state)
        }
        return collection
    }

    public func renameSmartCollection(
        id: UUID,
        name: String,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        guard let existing = state.smartCollections.first(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }
        let (collection, changed) = try WorkoutLibraryStateEdits.updateSmartCollection(
            id: id, name: name, query: existing.query, policy: policy, in: &state
        )
        if changed {
            try store.save(state)
        }
        return collection
    }

    public func deleteSmartCollection(id: UUID) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        try WorkoutLibraryStateEdits.deleteSmartCollection(id: id, in: &state)
        try store.save(state)
    }

    public func reorderSmartCollections(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var state = try loadOrCreateState()
        if try WorkoutLibraryStateEdits.reorderSmartCollections(orderedIDs, in: &state) {
            try store.save(state)
        }
    }

    // MARK: - Private helpers

    /// The stored state, or an empty one when nothing has been saved yet.
    private func loadOrCreateState() throws -> WorkoutLibraryState {
        try store.loadState() ?? WorkoutLibraryState()
    }
}
