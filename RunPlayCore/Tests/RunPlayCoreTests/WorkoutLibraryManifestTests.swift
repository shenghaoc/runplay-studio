import XCTest
@testable import RunPlayCore

final class WorkoutLibraryManifestTests: XCTestCase {



    func testSanitizeRemovesMissingFavorites() {
        let a = UUID()
        let b = UUID()
        var manifest = WorkoutLibraryManifest(
            workoutIDs: [a],
            favoriteWorkoutIDs: [a, b]
        )
        manifest.sanitizeFavorites()
        XCTAssertEqual(manifest.favoriteWorkoutIDs, [a])
    }

}
