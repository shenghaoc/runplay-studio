import Foundation

/// The load-time manifest repair that `WorkoutLibraryStoreActor` applies
/// while it loads the library. Pure value work: the actor does every read
/// and write, in its own order, and calls these for the decisions.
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
        let needsPersist = hadAssignments
            || hadSelectionOrFavorites
            || !organizationReport.isEmpty
            || repaired.tags != manifest.tags
            || repaired.smartCollections != manifest.smartCollections
        return (repaired, needsPersist)
    }

    /// The manifest repaired for this load: favourites limited to listed
    /// workouts, a readable selection only when the saved one is not listed,
    /// and repaired organization. Also reports the organization repair and
    /// whether the manifest differs from the stored one.
    static func repairedManifest(_ manifest: WorkoutLibraryManifest, loadedIDs: [UUID]) -> ManifestRepair {
        // Use a readable in-memory selection, but preserve the saved one
        // so restoring a valid persisted selection can restore that too.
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
        workingManifest.sanitizeFavorites()

        let organizationChanged =
            workingManifest.tags != manifest.tags
            || workingManifest.tagAssignments != manifest.tagAssignments
            || workingManifest.smartCollections != manifest.smartCollections
            || workingManifest.routeGroups != manifest.routeGroups
            || workingManifest.routeGroupAssignments != manifest.routeGroupAssignments
        let manifestNeedsRepair = workingManifest.selectedWorkoutID != manifest.selectedWorkoutID
            || favoritesNeedRepair
            || organizationChanged
        return ManifestRepair(
            manifest: workingManifest,
            selectedWorkoutID: selectedWorkoutID,
            favoriteIDs: favoriteIDs,
            organizationReport: organizationReport,
            needsRepair: manifestNeedsRepair
        )
    }
}
