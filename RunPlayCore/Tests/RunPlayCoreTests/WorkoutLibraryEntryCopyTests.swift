import XCTest
@testable import RunPlayCore

/// Each `with…` copy method changes only its own fields. Every other stored
/// property, `routeGroupID` included, reaches the copy unchanged.
final class WorkoutLibraryEntryCopyTests: XCTestCase {

    func testWithFavoriteKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withFavorite(false)

        XCTAssertFalse(copy.isFavorite)
        assertStoredProperties(of: copy, match: original, except: ["isFavorite"])
    }

    func testWithTagsKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let newTag = UUID()
        let copy = original.withTags(tagIDs: [newTag], tagNames: ["Track"])

        XCTAssertEqual(copy.tagIDs, [newTag])
        XCTAssertEqual(copy.tagNames, ["Track"])
        XCTAssertEqual(
            copy.tagRevision,
            WorkoutLibraryEntry.makeTagRevision(tagIDs: [newTag], tagNames: ["Track"])
        )
        assertStoredProperties(
            of: copy,
            match: original,
            except: ["tagIDs", "tagNames", "tagRevision"]
        )
    }

    func testWithManifestIndexKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withManifestIndex(2)

        XCTAssertEqual(copy.manifestIndex, 2)
        assertStoredProperties(of: copy, match: original, except: ["manifestIndex"])
    }

    func testWithRouteGroupIDKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withRouteGroupID(nil)

        XCTAssertNil(copy.routeGroupID)
        assertStoredProperties(of: copy, match: original, except: ["routeGroupID"])
    }

    // MARK: - Helpers

    /// An entry whose every stored property differs from its initializer
    /// default, so a copy that falls back to a default is visible.
    private func makeEntry() -> WorkoutLibraryEntry {
        let tagID = UUID()
        return WorkoutLibraryEntry(
            id: UUID(),
            manifestIndex: 7,
            isFavorite: true,
            displayName: "Morning Run",
            metadataName: "Morning Run",
            notes: "Easy pace",
            activityType: "running",
            deviceName: "Synthetic Watch",
            source: .fit,
            importProvider: .singleFile,
            originalFilename: "morning.fit",
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            totalDistanceMeters: 10_000,
            activePaceSecondsPerKilometer: 300,
            totalElapsedSeconds: 3_000,
            hasHeartRate: true,
            hasCorrectedElevation: true,
            hasRecordedLaps: true,
            nameNotesRevision: "Morning Run|Easy pace",
            tagIDs: [tagID],
            tagNames: ["Long"],
            routeGroupID: UUID()
        )
    }

    /// Compares every stored property by reflection, so a property added
    /// later is checked without a change to this test.
    private func assertStoredProperties(
        of copy: WorkoutLibraryEntry,
        match original: WorkoutLibraryEntry,
        except changed: Set<String>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let originalChildren = Mirror(reflecting: original).children
        let copyChildren = Array(Mirror(reflecting: copy).children)
        XCTAssertEqual(originalChildren.count, copyChildren.count, file: file, line: line)
        XCTAssertTrue(
            changed.isSubset(of: Set(originalChildren.compactMap(\.label))),
            "unknown property in \(changed.sorted())",
            file: file,
            line: line
        )
        for (expected, actual) in zip(originalChildren, copyChildren) {
            guard let label = expected.label, !changed.contains(label) else { continue }
            XCTAssertEqual(actual.label, label, file: file, line: line)
            XCTAssertEqual(
                String(reflecting: actual.value),
                String(reflecting: expected.value),
                "\(label) changed",
                file: file,
                line: line
            )
        }
    }
}
