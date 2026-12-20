import Foundation
import Testing
@testable import RunPlayCore

/// Each `with…` copy method changes only its own fields. Every other stored
/// property, `routeGroupID` included, reaches the copy unchanged.
@Suite struct WorkoutLibraryEntryCopyTests {

    @Test func testWithFavoriteKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withFavorite(false)

        #expect(!copy.isFavorite)
        assertStoredProperties(of: copy, match: original, except: ["isFavorite"])
    }

    @Test func testWithTagsKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let newTag = UUID()
        let copy = original.withTags(tagIDs: [newTag], tagNames: ["Track"])

        #expect(copy.tagIDs == [newTag])
        #expect(copy.tagNames == ["Track"])
        #expect(
            copy.tagRevision == WorkoutLibraryEntry.makeTagRevision(tagIDs: [newTag], tagNames: ["Track"])
        )
        assertStoredProperties(
            of: copy,
            match: original,
            except: ["tagIDs", "tagNames", "tagRevision"]
        )
    }

    @Test func testWithManifestIndexKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withManifestIndex(2)

        #expect(copy.manifestIndex == 2)
        assertStoredProperties(of: copy, match: original, except: ["manifestIndex"])
    }

    @Test func testWithRouteGroupIDKeepsEveryOtherStoredProperty() {
        let original = makeEntry()
        let copy = original.withRouteGroupID(nil)

        #expect(copy.routeGroupID == nil)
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
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let originalChildren = Mirror(reflecting: original).children
        let copyChildren = Array(Mirror(reflecting: copy).children)
        #expect(originalChildren.count == copyChildren.count, sourceLocation: sourceLocation)
        #expect(
            changed.isSubset(of: Set(originalChildren.compactMap(\.label))),
            "unknown property in \(changed.sorted())",
            sourceLocation: sourceLocation
        )
        for (expected, actual) in zip(originalChildren, copyChildren) {
            guard let label = expected.label, !changed.contains(label) else { continue }
            #expect(actual.label == label, sourceLocation: sourceLocation)
            #expect(
                String(reflecting: actual.value) == String(reflecting: expected.value),
                "\(label) changed",
                sourceLocation: sourceLocation
            )
        }
    }
}
