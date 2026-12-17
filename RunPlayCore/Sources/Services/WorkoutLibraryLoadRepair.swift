import Foundation

/// The load-time upgrade and manifest repair that `WorkoutLibraryStoreActor`
/// applies while it loads the library. Pure value work: the actor does every
/// read and write, in its own order, and calls these for the decisions.
enum WorkoutLibraryLoadRepair {

    /// A manifest repaired against the workouts that loaded, with the
    /// selection and favourites it was built from.
    struct ManifestRepair {
        let manifest: WorkoutLibraryManifest
        let selectedWorkoutID: UUID?
        let favoriteIDs: Set<UUID>
        let organizationReport: WorkoutLibraryManifest.RepairReport
        let needsRepair: Bool
    }

    /// An empty library's manifest repaired: user-defined tags and smart
    /// collections stay, while assignments, route groups, selection and
    /// favourites, which cannot apply without library rows, are dropped.
    /// `needsPersist` is true when the repaired manifest differs from the
    /// stored one.
    static func repairedEmptyManifest(
        _ manifest: WorkoutLibraryManifest
    ) -> (manifest: WorkoutLibraryManifest, needsPersist: Bool) {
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
        return (repaired, needsPersist)
    }

    /// Whether `upgradeIfNeeded` has anything to do for this workout.
    static func needsUpgrade(_ workout: RunWorkout) -> Bool {
        workout.normalizationVersion < RunWorkout.currentNormalizationVersion
            || (workout.normalizationVersion == RunWorkout.currentNormalizationVersion
                && workout.analysisVersion < RunWorkout.currentAnalysisVersion)
    }

    /// Re-normalizes a workout below the current normalization version, or
    /// reanalyzes one below the current analysis version. Returns whether it
    /// was upgraded; a failed normalization keeps the workout with a warning.
    static func upgradeIfNeeded(_ workout: inout RunWorkout, shortID: String, warnings: inout [String]) -> Bool {
        var upgraded = false
        if workout.normalizationVersion < RunWorkout.currentNormalizationVersion {
            let distancePolicy = migrationDistancePolicy(for: workout)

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
    static func migrationDistancePolicy(for workout: RunWorkout) -> RouteDistancePolicy {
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

    /// The manifest repaired for this load: favourites limited to listed
    /// workouts, a readable selection only when the saved one is not listed,
    /// and repaired organization at the current schema. Also reports the
    /// organization repair and whether the manifest differs from the stored
    /// one.
    static func repairedManifest(_ manifest: WorkoutLibraryManifest, loadedIDs: [UUID]) -> ManifestRepair {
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
}
