import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WorkoutLibraryManifestTests {



    @Test func testSanitizeRemovesMissingFavorites() {
        let a = UUID()
        let b = UUID()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [a],
            favoriteWorkoutIDs: [a, b]
        )
        manifest.sanitizeFavorites()
        #expect(manifest.favoriteWorkoutIDs == [a])
    }

}
