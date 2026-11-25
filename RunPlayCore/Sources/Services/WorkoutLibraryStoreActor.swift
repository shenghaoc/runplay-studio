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
/// The underlying `WorkoutLibraryStoring` implementation is never accessed
/// directly from outside.
public actor WorkoutLibraryStoreActor {

    private let store: WorkoutLibraryStoring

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

    /// Installs the representative-loader suspension test seam. Internal
    /// test access to the stored property above; production never calls it.
    func setRouteGroupRepresentativeLoaderSuspension(_ hook: (@Sendable () async -> Void)?) {
        routeGroupRepresentativeLoaderSuspension = hook
    }

    /// Create a store actor backed by the given storage implementation.
    ///
    /// - Parameter store: The low-level storage implementation (injectable for testing).
    public init(store: WorkoutLibraryStoring) {
        self.store = store
    }

    // MARK: - Load Library

    /// Load readable workouts without removing unreadable snapshots or their entries.
    ///
    /// This replaces the synchronous `WorkoutLibraryLoader` with actor-isolated logic.
    public func loadLibrary() -> WorkoutLibraryLoadResult {
        recoverStaleState()
        do {
            let manifest = try store.loadManifest()
            guard !manifest.workoutIDs.isEmpty else {
                return loadEmptyLibrary(manifest)
            }

            let read = loadWorkouts(ids: manifest.workoutIDs)
            let loaded = read.loaded
            let unloadableIDs = read.unloadableIDs
            var warnings = read.warnings

            let repair = Self.repairedManifest(manifest, loadedIDs: read.loadedIDs)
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
        var repaired = manifest
        let hadAssignments = !repaired.tagAssignments.isEmpty
        let hadSelectionOrFavorites = repaired.selectedWorkoutID != nil
            || !repaired.favoriteWorkoutIDs.isEmpty
        repaired.selectedWorkoutID = nil
        repaired.favoriteWorkoutIDs = []
        repaired.tagAssignments = []
        repaired.routeGroups = []
        repaired.routeGroupAssignments = []
        let organizationReport = repaired.repairOrganization()
        repaired.upgradeSchemaVersionIfNeeded()
        let needsPersist = hadAssignments
            || hadSelectionOrFavorites
            || !organizationReport.isEmpty
            || repaired.version != manifest.version
            || repaired.tags != manifest.tags
            || repaired.smartCollections != manifest.smartCollections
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

    /// The workouts read from the store, upgrading and re-saving an outdated
    /// one. A workout that cannot be read is kept in the manifest: its ID is
    /// listed as unloadable, with its error as a warning.
    private func loadWorkouts(
        ids: [UUID]
    ) -> (loaded: [RunWorkout], loadedIDs: [UUID], unloadableIDs: [UUID], warnings: [String]) {
        var loaded: [RunWorkout] = []
        var loadedIDs: [UUID] = []
        var unloadableIDs: [UUID] = []
        var warnings: [String] = []

        for id in ids {
            let shortID = String(id.uuidString.prefix(8))
            do {
                var workout = try store.loadWorkout(id: id)
                loadedIDs.append(id)

                let upgraded = upgradeIfNeeded(&workout, shortID: shortID, warnings: &warnings)
                loaded.append(workout)

                if upgraded {
                    // FileWorkoutLibraryStore replaces each snapshot
                    // atomically. A failed rewrite leaves the original
                    // legacy file intact and the upgraded workout visible
                    // in memory; migration is retried on the next launch.
                    do {
                        try store.saveWorkout(workout)
                    } catch {
                        warnings.append(
                            coreLocalized("Workout \(shortID)… was upgraded in memory but could not be saved: \(error.localizedDescription)")
                        )
                    }
                }
            } catch {
                unloadableIDs.append(id)
                warnings.append(error.localizedDescription)
            }
        }
        return (loaded, loadedIDs, unloadableIDs, warnings)
    }

    /// Re-normalizes a workout below the current normalization version, or
    /// reanalyzes one below the current analysis version. Returns whether it
    /// was upgraded; a failed normalization keeps the workout with a warning.
    private func upgradeIfNeeded(_ workout: inout RunWorkout, shortID: String, warnings: inout [String]) -> Bool {
        var upgraded = false
        if workout.normalizationVersion < RunWorkout.currentNormalizationVersion {
            let distancePolicy = Self.migrationDistancePolicy(for: workout)

            do {
                try WorkoutAnalyzer().normalizeAndAnalyze(
                    &workout,
                    distancePolicy: distancePolicy,
                    // Library loading is synchronous and recovery-oriented.
                    // Interactive imports use the cancellable default.
                    isCancelled: { false }
                )
                upgraded = true
            } catch {
                // A decoded workout remains usable even if quality
                // processing fails. Keep it visible and retry later.
                warnings.append(
                    coreLocalized("Workout \(shortID)… route quality could not be upgraded: \(error.localizedDescription)")
                )
            }
        } else if workout.normalizationVersion <= RunWorkout.currentNormalizationVersion,
                  workout.analysisVersion < RunWorkout.currentAnalysisVersion {
            WorkoutAnalyzer().reanalyzePreservingRoutePoints(&workout)
            upgraded = true
        }
        return upgraded
    }

    /// The distance policy that re-normalizes a stored workout from the
    /// distance source it recorded.
    private static func migrationDistancePolicy(for workout: RunWorkout) -> RouteDistancePolicy {
        switch workout.routeDistanceSource {
        case .coordinateDerived:
            return .computeFromCoordinates
        case .deviceSupplied:
            return .useSuppliedDistancesWhenValid
        case .mixed:
            let suppliedSegments = Set(
                workout.routeDistanceProvenance.segmentSources.enumerated().compactMap {
                    $0.element == .deviceSupplied ? $0.offset : nil
                }
            )
            return suppliedSegments.isEmpty
                ? .useSuppliedDistancesPerSegment
                : .useSuppliedDistancesForSegments(suppliedSegments)
        case .legacyUnknown:
            return RouteQualityProcessor.legacyDistancePolicy(
                for: workout.routePoints,
                source: workout.source
            )
        }
    }

    /// A manifest repaired against the workouts that loaded, with the
    /// selection and favourites it was built from.
    private struct ManifestRepair {
        let manifest: WorkoutLibraryManifest
        let selectedWorkoutID: UUID?
        let favoriteIDs: Set<UUID>
        let organizationReport: WorkoutLibraryManifest.RepairReport
        let needsRepair: Bool
    }

    /// The manifest repaired for this load: favourites limited to listed
    /// workouts, a readable selection only when the saved one is not listed,
    /// and repaired organization at the current schema. Also reports the
    /// organization repair and whether the manifest differs from the stored
    /// one.
    private static func repairedManifest(_ manifest: WorkoutLibraryManifest, loadedIDs: [UUID]) -> ManifestRepair {
        // Use a readable in-memory selection, but preserve the saved one
        // so restoring compatibility can restore that selection too.
        let selectedWorkoutID = manifest.selectedWorkoutID.flatMap { selectedID in
            loadedIDs.contains(selectedID) ? selectedID : nil
        } ?? loadedIDs.first

        let referencedIDs = Set(manifest.workoutIDs)
        let favoriteIDs = manifest.favoriteWorkoutIDs.intersection(referencedIDs)
        let favoritesNeedRepair = favoriteIDs != manifest.favoriteWorkoutIDs

        var workingManifest = manifest
        if manifest.selectedWorkoutID.map(referencedIDs.contains) != true {
            workingManifest.selectedWorkoutID = selectedWorkoutID
        }
        workingManifest.favoriteWorkoutIDs = favoriteIDs
        let organizationReport = workingManifest.repairOrganization()
        workingManifest.upgradeSchemaVersionIfNeeded()
        if workingManifest.version == WorkoutLibraryManifest.currentVersion {
            workingManifest.sanitizeFavorites()
        }

        let organizationChanged =
            workingManifest.tags != manifest.tags
            || workingManifest.tagAssignments != manifest.tagAssignments
            || workingManifest.smartCollections != manifest.smartCollections
            || workingManifest.routeGroups != manifest.routeGroups
            || workingManifest.routeGroupAssignments != manifest.routeGroupAssignments
        let manifestNeedsRepair = workingManifest.selectedWorkoutID != manifest.selectedWorkoutID
            || favoritesNeedRepair
            || organizationChanged
            || manifest.version != WorkoutLibraryManifest.currentVersion
        return ManifestRepair(
            manifest: workingManifest,
            selectedWorkoutID: selectedWorkoutID,
            favoriteIDs: favoriteIDs,
            organizationReport: organizationReport,
            needsRepair: manifestNeedsRepair
        )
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
        try store.saveWorkout(workout)

        manifest.workoutIDs.append(workout.id)
        if select {
            manifest.selectedWorkoutID = workout.id
        }

        do {
            try store.saveManifest(manifest)
        } catch {
            // Rollback: remove the workout file we just wrote.
            do {
                try store.deleteWorkout(id: workout.id)
            } catch let cleanupError {
                throw WorkoutLibraryError.writeFailed(
                    coreLocalized("Could not update the manifest (\(error.localizedDescription)); cleanup of the saved workout also failed (\(cleanupError.localizedDescription))")
                )
            }
            throw error
        }
    }

    // MARK: - Delete Workout

    /// Result of a delete operation.
    public enum DeleteResult: Sendable {
        /// The workout was in the manifest and was the selected workout.
        case deletedSelected
        /// The workout was in the manifest but was not the selected workout.
        case deletedNonSelected
        /// The workout was not in the manifest (e.g. a bundled demo).
        case notInManifest
    }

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
        if let removedAssignment = manifest.routeGroupAssignment(forWorkoutID: id),
           let removedGroupID = removedAssignment.groupID,
           let groupIndex = manifest.routeGroups.firstIndex(where: { $0.id == removedGroupID }) {
            manifest.routeGroupAssignments.removeAll { $0.workoutID == id }
            let remainingMemberIDs = manifest.routeGroupMemberIDs(groupID: removedGroupID)
            if remainingMemberIDs.isEmpty {
                manifest.routeGroups.remove(at: groupIndex)
            } else {
                if manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == id {
                    manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
                }
                if manifest.routeGroups[groupIndex].representativeSummary?.workoutID == id {
                    manifest.routeGroups[groupIndex].representativeSummary = bestSummary(
                        amongWorkoutIDs: remainingMemberIDs,
                        in: manifest
                    )
                }
            }
            manifest.sortRouteGroupAssignmentsDeterministically()
        }
        if wasSelected {
            manifest.selectedWorkoutID = newSelectedID
        }
        manifest.migrateToCurrentVersionIfNeeded()

        try store.saveManifest(manifest)

        do {
            try store.deleteWorkout(id: id)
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
        try? store.cleanupStaleStaging()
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

        try store.stageWorkout(workout, batchID: batch.id)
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
            try store.removeStaging(batchID: batch.id)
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
                try? store.removeStaging(batchID: batch.id)
                activeBatch = nil
                throw WorkoutLibraryStoreError.duplicateWorkoutID(id)
            }
        }

        // Promote staged files to final paths.
        do {
            try store.promoteStagedWorkouts(ids: stagedIDs, batchID: batch.id)
        } catch {
            try? store.removeStaging(batchID: batch.id)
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
                try? store.deleteWorkout(id: id)
            }
            try? store.removeStaging(batchID: batch.id)
            activeBatch = nil
            throw error
        }

        try? store.removeStaging(batchID: batch.id)
        activeBatch = nil
        return stagedIDs
    }

    /// Discard staging for a batch without modifying the library.
    public func rollbackBatchImport(_ batch: WorkoutLibraryBatchToken) {
        guard let active = activeBatch, active.token == batch else {
            // Still try to remove staging dir if present.
            try? store.removeStaging(batchID: batch.id)
            return
        }
        try? store.removeStaging(batchID: batch.id)
        activeBatch = nil
    }

    /// Whether a batch import is currently active.
    public var hasActiveBatch: Bool {
        activeBatch != nil
    }

    // MARK: - Personal records backfill

    /// One backfill step, reported after each workout so callers can apply
    /// updated snapshots incrementally.
    public struct PersonalRecordsBackfillUpdate: Sendable, Equatable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String
        /// The freshly computed snapshot to apply in memory, or `nil` when
        /// this workout already carried records and was only counted.
        public let computedWorkout: RunWorkout?

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String,
            computedWorkout: RunWorkout?
        ) {
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.computedWorkout = computedWorkout
        }
    }

    /// Final totals for one backfill pass.
    public struct PersonalRecordsBackfillResult: Sendable, Equatable {
        public let computedCount: Int
        public let skippedCount: Int
        /// Workouts an engine contract failure left without records. A
        /// cancelled pass never adds to this: cancellation ends the pass and
        /// returns the partial totals.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(
            computedCount: Int,
            skippedCount: Int,
            failedCount: Int,
            saveFailureCount: Int
        ) {
            self.computedCount = computedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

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
        var computed = 0
        var skipped = 0
        var failed = 0
        var saveFailures = 0

        for (index, workoutID) in workoutIDs.enumerated() {
            if Task.isCancelled { break }

            // Yield so concurrent library operations interleave with a long
            // backfill instead of waiting for the whole pass.
            await Task.yield()
            if Task.isCancelled { break }

            guard var workout = try? store.loadWorkout(id: workoutID) else {
                failed += 1
                continue
            }
            let name = workout.displayName
            if workout.personalRecords != nil {
                skipped += 1
                progress?(PersonalRecordsBackfillUpdate(
                    completedCount: index + 1,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    computedWorkout: nil
                ))
                continue
            }

            let elevationProfile = ElevationProfile(
                routePoints: workout.routePoints,
                policy: policy
            )
            let context = WorkoutAnalysisContext(
                routePoints: workout.routePoints,
                elevationProfile: elevationProfile,
                movementProfile: nil,
                standaloneHeartRateSamples: workout.heartRateSourceSeries
            )
            do {
                let detection = try SegmentDetector.detectSegmentsAndPersonalRecords(
                    from: workout,
                    context: context,
                    policy: policy,
                    isCancelled: { Task.isCancelled }
                )
                workout.personalRecords = WorkoutPersonalRecords(
                    windows: detection.records
                )
            } catch is CancellationError {
                // Not a failure: the marker stays unset so the next pass
                // recomputes this workout, and everything already saved
                // stays saved.
                break
            } catch {
                // An engine contract failure: leave this workout's marker
                // unset so a later pass retries it.
                failed += 1
                continue
            }

            do {
                try store.saveWorkout(workout)
            } catch {
                // Keep the in-memory update applicable but disclose that the
                // disk snapshot is still missing records; the next launch's
                // backfill retries it.
                saveFailures += 1
            }
            computed += 1
            progress?(PersonalRecordsBackfillUpdate(
                completedCount: index + 1,
                totalCount: workoutIDs.count,
                currentWorkoutName: name,
                computedWorkout: workout
            ))
        }

        return PersonalRecordsBackfillResult(
            computedCount: computed,
            skippedCount: skipped,
            failedCount: failed,
            saveFailureCount: saveFailures
        )
    }

    // MARK: - Training load backfill

    /// One training-load backfill step, reported after each workout so
    /// callers can apply updated snapshots incrementally.
    public struct TrainingLoadBackfillUpdate: Sendable, Equatable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String
        /// The freshly computed snapshot to apply in memory, or `nil` when
        /// this workout already carried a current load and was only counted.
        public let computedWorkout: RunWorkout?

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String,
            computedWorkout: RunWorkout?
        ) {
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.computedWorkout = computedWorkout
        }
    }

    /// Final totals for one training-load backfill pass.
    public struct TrainingLoadBackfillResult: Sendable, Equatable {
        public let computedCount: Int
        public let skippedCount: Int
        /// Workouts a compute failure left with their previous (or absent)
        /// load. A cancelled pass never adds to this.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(
            computedCount: Int,
            skippedCount: Int,
            failedCount: Int,
            saveFailureCount: Int
        ) {
            self.computedCount = computedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

    /// Compute and persist the heart-rate training load for every library
    /// workout whose snapshot is missing one or carries a stale profile.
    ///
    /// One rule covers both targets: a snapshot is current when its stored
    /// `trainingLoad.profile` equals `profile`; absence and a profile
    /// mismatch both mean recompute. New imports and re-analyzed snapshots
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
        var computed = 0
        var skipped = 0
        var failed = 0
        var saveFailures = 0

        for (index, workoutID) in workoutIDs.enumerated() {
            if Task.isCancelled { break }

            await Task.yield()
            if Task.isCancelled { break }

            guard var workout = try? store.loadWorkout(id: workoutID) else {
                failed += 1
                continue
            }
            let name = workout.displayName
            if workout.trainingLoad?.isCurrent(for: profile) == true {
                skipped += 1
                progress?(TrainingLoadBackfillUpdate(
                    completedCount: index + 1,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    computedWorkout: nil
                ))
                continue
            }

            do {
                let load = try TrainingLoadCalculator.compute(
                    for: workout,
                    profile: profile,
                    referenceYear: referenceYear,
                    isCancelled: { Task.isCancelled }
                )
                workout.trainingLoad = load
            } catch is CancellationError {
                // Not a failure: the previous marker stays, everything
                // already saved stays, and the next pass resumes here.
                break
            } catch {
                // Leave the previous (or absent) load so a later pass
                // retries this workout.
                failed += 1
                continue
            }

            do {
                try store.saveWorkout(workout)
            } catch {
                // Keep the in-memory update applicable but disclose that
                // the disk snapshot is still stale; the next pass retries.
                saveFailures += 1
            }
            computed += 1
            progress?(TrainingLoadBackfillUpdate(
                completedCount: index + 1,
                totalCount: workoutIDs.count,
                currentWorkoutName: name,
                computedWorkout: workout
            ))
        }

        return TrainingLoadBackfillResult(
            computedCount: computed,
            skippedCount: skipped,
            failedCount: failed,
            saveFailureCount: saveFailures
        )
    }

    // MARK: - DEM elevation

    /// Progress for one DEM elevation pass over the library.
    public struct DEMElevationPassUpdate: Sendable {
        public let completedCount: Int
        public let totalCount: Int
        public let currentWorkoutName: String?
        /// The corrected workout as saved; `nil` when it was skipped.
        public let correctedWorkout: RunWorkout?

        public init(
            completedCount: Int,
            totalCount: Int,
            currentWorkoutName: String?,
            correctedWorkout: RunWorkout?
        ) {
            self.completedCount = completedCount
            self.totalCount = totalCount
            self.currentWorkoutName = currentWorkoutName
            self.correctedWorkout = correctedWorkout
        }
    }

    /// Final totals for one DEM elevation pass.
    public struct DEMElevationPassResult: Sendable, Equatable {
        /// Workouts corrected, whatever the outcome: applied, no coverage, or
        /// over the tile budget.
        public let correctedCount: Int
        /// Workouts left as they were: opted out, current for the tile set,
        /// or re-checked for new tiles without any change.
        public let skippedCount: Int
        /// Workouts that could not be loaded or corrected; they keep their
        /// previous elevation. A cancelled pass never adds to this.
        public let failedCount: Int
        public let saveFailureCount: Int

        public init(correctedCount: Int, skippedCount: Int, failedCount: Int, saveFailureCount: Int) {
            self.correctedCount = correctedCount
            self.skippedCount = skippedCount
            self.failedCount = failedCount
            self.saveFailureCount = saveFailureCount
        }
    }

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
        var corrected = 0
        var skipped = 0
        var failed = 0
        var saveFailures = 0

        for (index, workoutID) in workoutIDs.enumerated() {
            if Task.isCancelled { break }

            await Task.yield()
            if Task.isCancelled { break }

            guard var workout = try? store.loadWorkout(id: workoutID) else {
                failed += 1
                continue
            }
            let name = workout.displayName
            if let record = workout.demElevationCorrection, !record.shouldRecorrect(with: tileSet) {
                skipped += 1
                progress?(DEMElevationPassUpdate(
                    completedCount: index + 1,
                    totalCount: workoutIDs.count,
                    currentWorkoutName: name,
                    correctedWorkout: nil
                ))
                continue
            }

            let previousRecord = workout.demElevationCorrection
            let previousPoints = workout.routePoints
            do {
                try corrector.correct(&workout, using: source, isCancelled: { Task.isCancelled })
            } catch is CancellationError {
                // Not a failure: the workout keeps its previous elevation and
                // record, so the next pass corrects it.
                break
            } catch {
                failed += 1
                continue
            }

            if var unchanged = previousRecord, let record = workout.demElevationCorrection {
                unchanged.correctedAt = record.correctedAt
                if unchanged == record, workout.routePoints == previousPoints {
                    skipped += 1
                    progress?(DEMElevationPassUpdate(
                        completedCount: index + 1,
                        totalCount: workoutIDs.count,
                        currentWorkoutName: name,
                        correctedWorkout: nil
                    ))
                    continue
                }
            }

            do {
                try store.saveWorkout(workout)
            } catch {
                // The in-memory update still applies; the next pass retries
                // the snapshot on disk.
                saveFailures += 1
            }
            corrected += 1
            progress?(DEMElevationPassUpdate(
                completedCount: index + 1,
                totalCount: workoutIDs.count,
                currentWorkoutName: name,
                correctedWorkout: workout
            ))
        }

        return DEMElevationPassResult(
            correctedCount: corrected,
            skippedCount: skipped,
            failedCount: failed,
            saveFailureCount: saveFailures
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
        return try store.loadWorkout(id: workoutID)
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


    /// Final totals for one incremental route-group assignment pass.
    ///
    /// `groups` and `assignments` mirror the manifest state the pass
    /// persisted, after merging into the re-read snapshot. The counts are
    /// computed totals: they describe what the pass decided, not what the
    /// final write persisted. When writes interleave, `joinedCount` and
    /// `createdCount` can therefore exceed the records actually written. A
    /// workout the pass matched may have left the library, had its record
    /// re-decided (a removal, a merge, an overlapping pass), or lost its
    /// group while the pass was suspended; no record is written for it, but
    /// it is still counted. Persisted state is always right; the counts feed
    /// progress reporting only. There is deliberately no committed-count API.
    /// `testNewcomerFallsBackToBacklogWhenMergeTargetIsGoneByFinalWrite` in
    /// `RouteGroupingStoreActorTests` pins this: it reports one join while
    /// no record survives.
    public struct RouteGroupAssignmentPassResult: Sendable, Equatable {
        /// Complete group list after the pass.
        public let groups: [WorkoutRouteGroup]
        /// Complete assignment list after the pass (not just the new ones).
        public let assignments: [WorkoutRouteGroupAssignment]
        /// New workouts that joined an existing group (pass computation;
        /// not all may have been persisted — see the type discussion).
        public let joinedCount: Int
        /// New workouts that founded a new group (pass computation; not
        /// all may have been persisted — see the type discussion).
        public let createdCount: Int
        /// Workouts that could not be loaded in the pass's pre-await scan
        /// and stay unassigned.
        public let failedCount: Int

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment],
            joinedCount: Int,
            createdCount: Int,
            failedCount: Int
        ) {
            self.groups = groups
            self.assignments = assignments
            self.joinedCount = joinedCount
            self.createdCount = createdCount
            self.failedCount = failedCount
        }
    }

    /// Final totals for one full route-group re-cluster pass.
    public struct RouteGroupReclusterPassResult: Sendable, Equatable {
        public let groups: [WorkoutRouteGroup]
        public let assignments: [WorkoutRouteGroupAssignment]
        /// Workouts included in the pass.
        public let workoutCount: Int
        /// Workouts that could not be loaded and stay unassigned.
        public let failedCount: Int

        public init(
            groups: [WorkoutRouteGroup],
            assignments: [WorkoutRouteGroupAssignment],
            workoutCount: Int,
            failedCount: Int
        ) {
            self.groups = groups
            self.assignments = assignments
            self.workoutCount = workoutCount
            self.failedCount = failedCount
        }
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
                let workout = try store.loadWorkout(id: workoutID)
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
        Self.upsertPassGroups(
            result.groups, passGroupsByID: passGroupsByID, currentGroupIDs: currentGroupIDs,
            preAwaitGroupsByID: preAwaitGroupsByID, into: &current
        )
        let redirectedTargetsBySourceID = applyPassAssignments(
            result.assignments, survivingIDs: survivingIDs, currentGroupIDs: currentGroupIDs,
            preAwaitGroupIDs: preAwaitGroupIDs, policy: policy, into: &current
        )
        Self.adoptRedirectedSummaries(
            redirectedTargetsBySourceID, passGroupsByID: passGroupsByID, into: &current
        )
        reconcileTransplantedRouteGroups(in: &current)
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
    /// one; the pass only ever touches the nil-marker backlog and fresh
    /// imports. Counts the workouts not in the library or not loadable.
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
               existing.algorithmVersion == policy.algorithmVersion {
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

    /// Upserts the pass's groups into the re-read manifest: a group the
    /// re-read copy has keeps that copy's user intent, and a group only the
    /// pass created is appended.
    private static func upsertPassGroups(
        _ passGroups: [WorkoutRouteGroup],
        passGroupsByID: [UUID: WorkoutRouteGroup],
        currentGroupIDs: Set<UUID>,
        preAwaitGroupsByID: [UUID: WorkoutRouteGroup],
        into current: inout WorkoutLibraryManifest
    ) {
        current.routeGroups = current.routeGroups.map { fresh in
            guard var passGroup = passGroupsByID[fresh.id] else { return fresh }
            passGroup.name = fresh.name
            passGroup.derivedName = fresh.derivedName
            passGroup.pinnedRepresentativeWorkoutID = fresh.pinnedRepresentativeWorkoutID
            if fresh.pinnedRepresentativeWorkoutID != nil {
                passGroup.representativeSummary = fresh.representativeSummary
            } else if let freshSummary = fresh.representativeSummary,
                      let preAwait = preAwaitGroupsByID[fresh.id],
                      preAwait.representativeSummary != freshSummary {
                // A writer changed this group's summary inside the window (a
                // merge into it re-ranked it against the source's). Keep the
                // higher-ranked of the two rather than overwriting the
                // re-read summary with the pass's pre-merge one (#200). A
                // summary that now points at a non-member is repaired by
                // `reconcileTransplantedRouteGroups` below.
                if let passSummary = passGroup.representativeSummary {
                    if !passSummary.ranksAbove(freshSummary) {
                        passGroup.representativeSummary = freshSummary
                    }
                } else {
                    passGroup.representativeSummary = freshSummary
                }
            }
            return passGroup
        }
        // Only groups the pass created (absent pre-await too) keep the
        // pass's copy as their sole description. A group that existed
        // pre-await and is gone from the re-read copy was removed by
        // another writer inside the window — a merge moved its members
        // away, or it emptied out — and must not be resurrected. A workout
        // the pass matched into a group merged away inside the window
        // follows the merge journal to the surviving merge target, where
        // the user put its siblings. Otherwise — the group emptied out, or
        // the journal chain ends at a group that is gone too — its record
        // references the missing group, which
        // `migrateToCurrentVersionIfNeeded()` drops to record absence — the
        // backlog marker — so the next pass re-matches it.
        var appendedGroupIDs = Set<UUID>()
        for group in passGroups
        where !currentGroupIDs.contains(group.id) && preAwaitGroupsByID[group.id] == nil {
            guard appendedGroupIDs.insert(group.id).inserted else { continue }
            current.routeGroups.append(group)
        }
    }

    /// Writes each pass assignment the re-read manifest has not re-decided
    /// at the current version, redirecting one whose group was merged away
    /// inside the window to the merge target. Returns the redirects.
    private func applyPassAssignments(
        _ assignments: [WorkoutRouteGroupAssignment],
        survivingIDs: Set<UUID>,
        currentGroupIDs: Set<UUID>,
        preAwaitGroupIDs: Set<UUID>,
        policy: RouteGroupingPolicy,
        into current: inout WorkoutLibraryManifest
    ) -> [UUID: UUID] {
        var redirectedTargetsBySourceID: [UUID: UUID] = [:]
        for var assignment in assignments {
            guard survivingIDs.contains(assignment.workoutID) else { continue }
            if let freshRecord = current.routeGroupAssignment(forWorkoutID: assignment.workoutID),
               freshRecord.algorithmVersion == policy.algorithmVersion {
                continue
            }
            if let groupID = assignment.groupID,
               !currentGroupIDs.contains(groupID),
               preAwaitGroupIDs.contains(groupID),
               let targetID = mergeTarget(ofMergedAwayGroupID: groupID, among: currentGroupIDs) {
                assignment = WorkoutRouteGroupAssignment(
                    workoutID: assignment.workoutID,
                    groupID: targetID,
                    algorithmVersion: assignment.algorithmVersion
                )
                redirectedTargetsBySourceID[groupID] = targetID
            }
            current.setRouteGroupAssignment(assignment)
        }
        return redirectedTargetsBySourceID
    }

    private static func adoptRedirectedSummaries(
        _ redirectedTargetsBySourceID: [UUID: UUID],
        passGroupsByID: [UUID: WorkoutRouteGroup],
        into current: inout WorkoutLibraryManifest
    ) {
        // A redirected newcomer reaches the target the way it would have had
        // it joined the source before the merge: the target keeps its pin,
        // and an unpinned target adopts the pass's source summary — computed
        // over the source's members plus the newcomer — only when it
        // outranks the target's own, the same rule `mergeRouteGroups` uses.
        for (sourceID, targetID) in redirectedTargetsBySourceID {
            guard let sourceSummary = passGroupsByID[sourceID]?.representativeSummary,
                  let targetIndex = current.routeGroups.firstIndex(where: { $0.id == targetID }),
                  current.routeGroups[targetIndex].pinnedRepresentativeWorkoutID == nil,
                  let targetSummary = current.routeGroups[targetIndex].representativeSummary,
                  sourceSummary.ranksAbove(targetSummary)
            else { continue }
            current.routeGroups[targetIndex].representativeSummary = sourceSummary
        }
    }

    /// Backfills route-group assignment for every library workout whose
    /// record is missing or produced by an older algorithm version.
    ///
    /// This is the one-off migration for existing libraries (schema v4 adds
    /// no records on decode); new imports instead go through
    /// `assignRouteGroups(for:)` right after their commit. Idempotent by the
    /// same record-version rule.
    public func backfillRouteGroupAssignments(
        policy: RouteGroupingPolicy = .default,
        progress: (@Sendable (RouteGroupingPassProgress) -> Void)? = nil
    ) async throws -> RouteGroupAssignmentPassResult {
        try Task.checkCancellation()
        let manifest = try loadOrCreateManifest()
        let pendingIDs = manifest.workoutIDs.filter { workoutID in
            if let existing = manifest.routeGroupAssignment(forWorkoutID: workoutID) {
                return existing.algorithmVersion != policy.algorithmVersion
            }
            return true
        }
        return try await assignRouteGroups(
            for: pendingIDs,
            policy: policy,
            progress: progress
        )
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
            if let workout = try? store.loadWorkout(id: workoutID) {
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
        guard let index = manifest.routeGroups.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(id)
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        manifest.routeGroups[index].name = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    /// Merges one route group into another. Members move to the target
    /// group; the target keeps its own name and pin, and its derived
    /// representative only changes when the source's outranks it.
    public func mergeRouteGroups(sourceID: UUID, into targetID: UUID) throws {
        var manifest = try loadOrCreateManifest()
        guard sourceID != targetID else {
            throw WorkoutLibraryStoreError.invalidRouteGroup(coreLocalized("Cannot merge a route into itself."))
        }
        guard let sourceIndex = manifest.routeGroups.firstIndex(where: { $0.id == sourceID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(sourceID)
        }
        guard let targetIndex = manifest.routeGroups.firstIndex(where: { $0.id == targetID }) else {
            throw WorkoutLibraryStoreError.routeGroupNotFound(targetID)
        }

        for index in manifest.routeGroupAssignments.indices {
            if manifest.routeGroupAssignments[index].groupID == sourceID {
                manifest.routeGroupAssignments[index] = WorkoutRouteGroupAssignment(
                    workoutID: manifest.routeGroupAssignments[index].workoutID,
                    groupID: targetID,
                    algorithmVersion: manifest.routeGroupAssignments[index].algorithmVersion
                )
            }
        }
        let sourceSummary = manifest.routeGroups[sourceIndex].representativeSummary
        if manifest.routeGroups[targetIndex].pinnedRepresentativeWorkoutID == nil,
           let sourceSummary,
           let targetSummary = manifest.routeGroups[targetIndex].representativeSummary,
           sourceSummary.ranksAbove(targetSummary) {
            manifest.routeGroups[targetIndex].representativeSummary = sourceSummary
        }
        manifest.routeGroups.remove(at: sourceIndex)
        manifest.sortRouteGroupAssignmentsDeterministically()
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        guard let assignment = manifest.routeGroupAssignment(forWorkoutID: workoutID),
              let groupID = assignment.groupID,
              let groupIndex = manifest.routeGroups.firstIndex(where: { $0.id == groupID })
        else {
            return
        }

        manifest.setRouteGroupAssignment(WorkoutRouteGroupAssignment(
            workoutID: workoutID,
            groupID: nil,
            algorithmVersion: RouteGroupingPolicy.default.algorithmVersion
        ))

        // Repair the group's cached representative when the removed workout
        // was it, by rescanning the remaining members' snapshots. Bounded by
        // one group's membership; a manual action can afford it.
        let remainingMemberIDs = manifest.routeGroupMemberIDs(groupID: groupID)
        if remainingMemberIDs.isEmpty {
            manifest.routeGroups.remove(at: groupIndex)
        } else {
            if manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID == workoutID {
                manifest.routeGroups[groupIndex].pinnedRepresentativeWorkoutID = nil
            }
            let needsNewRepresentative =
                manifest.routeGroups[groupIndex].representativeSummary?.workoutID == workoutID
                || manifest.routeGroups[groupIndex].representativeSummary == nil
            if needsNewRepresentative, let replacement = bestSummary(
                amongWorkoutIDs: remainingMemberIDs,
                in: manifest
            ) {
                manifest.routeGroups[groupIndex].representativeSummary = replacement
            }
        }

        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        guard let workout = try? store.loadWorkout(id: workoutID) else {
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

    /// Follows `routeGroupMergeJournal` from a group merged away inside an
    /// assignment pass's window to the first merge target still present in
    /// `presentGroupIDs`, through chained merges (A into B, then B into C).
    /// Returns `nil` when the group was not merged away — it emptied out —
    /// or the chain ends at a group that is gone too. Bounded by the
    /// journal size, so it terminates without trusting the chain to be
    /// acyclic.
    private func mergeTarget(
        ofMergedAwayGroupID groupID: UUID,
        among presentGroupIDs: Set<UUID>
    ) -> UUID? {
        var candidate = groupID
        for _ in 0..<routeGroupMergeJournal.count {
            guard let next = routeGroupMergeJournal[candidate] else { return nil }
            if presentGroupIDs.contains(next) { return next }
            candidate = next
        }
        return nil
    }

    /// Reconciles route-group state transplanted from an assignment pass
    /// that ran across a suspension against the manifest's final
    /// assignment set: records of workouts that left the library are
    /// dropped, a group with no members left is removed, and a pin or
    /// cached representative summary referencing a workout that is not a
    /// member — deleted, or deliberately ungrouped while the pass was
    /// suspended — is repaired with `bestSummary` over the surviving
    /// members, the same primitives `deleteWorkout`'s repair path uses.
    private func reconcileTransplantedRouteGroups(
        in manifest: inout WorkoutLibraryManifest
    ) {
        let presentIDs = Set(manifest.workoutIDs)
        manifest.routeGroupAssignments.removeAll { !presentIDs.contains($0.workoutID) }
        var memberSetsByGroupID: [UUID: Set<UUID>] = [:]
        memberSetsByGroupID.reserveCapacity(manifest.routeGroups.count)
        for assignment in manifest.routeGroupAssignments {
            guard let groupID = assignment.groupID else { continue }
            memberSetsByGroupID[groupID, default: []].insert(assignment.workoutID)
        }
        var survivingGroups: [WorkoutRouteGroup] = []
        survivingGroups.reserveCapacity(manifest.routeGroups.count)
        for group in manifest.routeGroups {
            guard let members = memberSetsByGroupID[group.id], !members.isEmpty else { continue }
            var reconciled = group
            if let pinned = reconciled.pinnedRepresentativeWorkoutID,
               !members.contains(pinned) {
                reconciled.pinnedRepresentativeWorkoutID = nil
            }
            if let summary = reconciled.representativeSummary,
               !members.contains(summary.workoutID) {
                reconciled.representativeSummary = bestSummary(
                    amongWorkoutIDs: manifest.workoutIDs.filter { members.contains($0) },
                    in: manifest
                )
            }
            survivingGroups.append(reconciled)
        }
        manifest.routeGroups = survivingGroups
        manifest.sortRouteGroupAssignmentsDeterministically()
    }

    /// Derives the best representative summary among the given member IDs by
    /// loading their snapshots. Returns `nil` when none can be loaded.
    private func bestSummary(
        amongWorkoutIDs workoutIDs: [UUID],
        in manifest: WorkoutLibraryManifest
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

        var workout = try store.loadWorkout(id: workoutID)
        if workout.metadata.name == normalized.name, workout.metadata.notes == normalized.notes {
            return workout
        }

        workout.metadata.name = normalized.name
        workout.metadata.notes = normalized.notes
        try store.saveWorkout(workout)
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
        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: manifest.tags.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.tags)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        let tag = WorkoutTag(name: normalized.display, color: color)
        manifest.tags.append(tag)
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        guard let index = manifest.tags.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }

        let normalized: WorkoutTagPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.tags, excludingID: id)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        var tag = manifest.tags[index]
        if tag.name == normalized.display, tag.color == color {
            return tag
        }
        tag.name = normalized.display
        tag.color = color
        manifest.tags[index] = tag
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
        return tag
    }

    /// Delete a tag, removing assignments and saved-collection tag references.
    public func deleteTag(id: UUID) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        guard manifest.tags.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.tagNotFound(id)
        }
        manifest.deleteTag(id: id)
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    /// Reorder tag definitions. `orderedIDs` must be a permutation of existing tag IDs.
    public func reorderTags(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let currentIDs = manifest.tags.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Tag reorder list must include every tag exactly once."))
        }
        if orderedIDs == currentIDs {
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: manifest.tags.map { ($0.id, $0) })
        manifest.tags = orderedIDs.compactMap { byID[$0] }
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        guard manifest.workoutIDs.contains(workoutID) else {
            throw WorkoutLibraryStoreError.workoutNotInLibrary(workoutID)
        }

        let validTagIDs = Set(manifest.tags.map(\.id))
        guard tagIDs.isSubset(of: validTagIDs) else {
            if let missing = tagIDs.first(where: { !validTagIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.tagNotFound(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown tag in assignment."))
        }
        do {
            try policy.validateAssignmentCount(tagIDs.count)
        } catch let error as WorkoutTagPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
        }

        let current = manifest.tagIDs(forWorkoutID: workoutID)
        if current == tagIDs {
            return
        }
        manifest.setTagIDs(tagIDs, forWorkoutID: workoutID)
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        let libraryIDs = Set(manifest.workoutIDs)
        guard workoutIDs.isSubset(of: libraryIDs) else {
            if let missing = workoutIDs.first(where: { !libraryIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.workoutNotInLibrary(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown workout in bulk tag update."))
        }

        let validTagIDs = Set(manifest.tags.map(\.id))
        let referenced = addTagIDs.union(removeTagIDs)
        guard referenced.isSubset(of: validTagIDs) else {
            if let missing = referenced.first(where: { !validTagIDs.contains($0) }) {
                throw WorkoutLibraryStoreError.tagNotFound(missing)
            }
            throw WorkoutLibraryStoreError.invalidTag(coreLocalized("Unknown tag in bulk update."))
        }

        var changed = false
        for workoutID in workoutIDs {
            var next = manifest.tagIDs(forWorkoutID: workoutID)
            let before = next
            next.formUnion(addTagIDs)
            next.subtract(removeTagIDs)
            do {
                try policy.validateAssignmentCount(next.count)
            } catch let error as WorkoutTagPolicy.ValidationError {
                throw WorkoutLibraryStoreError.invalidTag(error.localizedDescription)
            }
            if next != before {
                manifest.setTagIDs(next, forWorkoutID: workoutID)
                changed = true
            }
        }

        if !changed {
            return
        }
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    // MARK: - Smart collections

    public func createSmartCollection(
        name: String,
        query: WorkoutLibrarySavedQuery,
        policy: WorkoutSmartCollectionPolicy = .default
    ) throws -> WorkoutSmartCollection {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            try policy.validateCanCreate(existingCount: manifest.smartCollections.count)
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(normalized, existing: manifest.smartCollections)
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = Self.sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(manifest.tags.map(\.id))
        )

        let collection = WorkoutSmartCollection(name: normalized.display, query: sanitizedQuery)
        manifest.smartCollections.append(collection)
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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
        guard let index = manifest.smartCollections.firstIndex(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }

        let normalized: WorkoutSmartCollectionPolicy.NormalizedName
        do {
            normalized = try policy.normalizeName(name)
            try policy.validateUniqueName(
                normalized,
                existing: manifest.smartCollections,
                excludingID: id
            )
            try policy.validateSavedQuery(query)
        } catch let error as WorkoutSmartCollectionPolicy.ValidationError {
            throw WorkoutLibraryStoreError.invalidSmartCollection(error.localizedDescription)
        }

        var sanitizedQuery = query
        sanitizedQuery.filter.tags = Self.sanitizeTagFilter(
            query.filter.tags,
            validTagIDs: Set(manifest.tags.map(\.id))
        )

        var collection = manifest.smartCollections[index]
        if collection.name == normalized.display, collection.query == sanitizedQuery {
            return collection
        }
        collection.name = normalized.display
        collection.query = sanitizedQuery
        manifest.smartCollections[index] = collection
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
        return collection
    }

    public func deleteSmartCollection(id: UUID) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        guard manifest.smartCollections.contains(where: { $0.id == id }) else {
            throw WorkoutLibraryStoreError.smartCollectionNotFound(id)
        }
        manifest.smartCollections.removeAll { $0.id == id }
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
    }

    public func reorderSmartCollections(_ orderedIDs: [UUID]) throws {
        try Task.checkCancellation()
        var manifest = try loadOrCreateManifest()
        let currentIDs = manifest.smartCollections.map(\.id)
        guard Set(orderedIDs) == Set(currentIDs), orderedIDs.count == currentIDs.count else {
            throw WorkoutLibraryStoreError.invalidSmartCollection(
                coreLocalized("Smart collection reorder list must include every collection exactly once.")
            )
        }
        if orderedIDs == currentIDs {
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: manifest.smartCollections.map { ($0.id, $0) })
        manifest.smartCollections = orderedIDs.compactMap { byID[$0] }
        manifest.migrateToCurrentVersionIfNeeded()
        try store.saveManifest(manifest)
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

    private static func sanitizeTagFilter(
        _ filter: WorkoutLibraryTagFilter,
        validTagIDs: Set<UUID>
    ) -> WorkoutLibraryTagFilter {
        switch filter {
        case .anyTags, .untaggedOnly:
            return filter
        case .selected(let tagIDs, let match):
            let kept = tagIDs.intersection(validTagIDs)
            if kept.isEmpty {
                return .anyTags
            }
            return .selected(tagIDs: kept, match: match)
        }
    }
}
