import Foundation
import RunPlayCore
import RunPlayPlatform

/// The bundled demo workouts shown when no persisted library exists.
///
/// Demos are loaded WITHOUT persisting them: they are not user library
/// entries.
enum BundledDemoWorkouts {
    /// The demos that load, in display order. A demo that fails to load is
    /// skipped silently.
    static func load(from bundle: Bundle = .main) -> [RunWorkout] {
        [
            loadWorkout(resource: "sample_run", extension: "json", subdirectory: nil, bundle: bundle),
            loadWorkout(resource: "comparison_park_run", extension: "json", subdirectory: "fixtures", bundle: bundle),
        ].compactMap { $0 }
    }

    private static func loadWorkout(
        resource: String,
        extension fileExtension: String,
        subdirectory: String?,
        bundle: Bundle
    ) -> RunWorkout? {
        let resourceSubdirectory = ["Resources", subdirectory]
            .compactMap { $0 }
            .joined(separator: "/")
        guard let url = bundle.url(
            forResource: resource,
            withExtension: fileExtension,
            subdirectory: resourceSubdirectory
        ) else {
            return nil
        }
        return try? WorkoutImporterFactory.importWorkout(from: url)
    }
}
