import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@MainActor
@Suite final class AppSessionPersistenceTests {
    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppSessionPersistenceTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test func testSnapshotJSONRoundTripsWithDurableOnlyState() throws {
        let workoutID = UUID()
        let peerID = UUID()
        let tagID = UUID()
        let collectionID = UUID()
        let query = WorkoutLibrarySavedQuery(
            searchText: "race",
            filter: WorkoutLibraryFilter(
                date: .custom(
                    start: Date(timeIntervalSince1970: 100),
                    end: Date(timeIntervalSince1970: 200)
                ),
                tags: .selected(tagIDs: [tagID], match: .all)
            ),
            sort: .distanceLongest
        )
        let snapshot = AppSessionSnapshot(
            destination: .smartCollection(collectionID),
            sidebarVisibilityRaw: "all",
            workout: AppSessionWorkoutState(tabRaw: "Charts", mapDisplayModeRaw: "3D"),
            library: AppSessionLibraryState(
                manualQuery: query,
                activeSmartCollectionID: collectionID,
                activeSmartCollectionModified: true,
                modifiedWorkingQuery: query
            ),
            heatmap: AppSessionHeatmapState(
                datePresetRaw: "custom",
                customStartDate: Date(timeIntervalSince1970: 300),
                customEndDate: Date(timeIntervalSince1970: 400),
                resolutionRaw: "fine",
                minimumWorkoutCount: 3
            ),
            comparison: AppSessionComparisonState(peerWorkoutID: peerID, distanceMeters: 250),
            replay: AppSessionReplayState(
                workoutID: workoutID,
                elapsedSeconds: 42,
                playbackSpeed: 2
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AppSessionSnapshot.self, from: data)

        #expect(decoded == snapshot)
        #expect(!String(decoding: data, as: UTF8.self).contains("routePoints"))
        #expect(!String(decoding: data, as: UTF8.self).contains("resultIDs"))
    }

    @Test func testValidatorRepairsDanglingReferencesAndClampsScalars() {
        let selectedID = UUID()
        let peerID = UUID()
        let collectionID = UUID()
        let knownTagID = UUID()
        let missingCollectionID = UUID()
        let snapshot = AppSessionSnapshot(
            destination: .smartCollection(missingCollectionID),
            workout: AppSessionWorkoutState(tabRaw: "Unknown", mapDisplayModeRaw: "sideways"),
            library: AppSessionLibraryState(
                manualQuery: WorkoutLibrarySavedQuery(
                    searchText: String(repeating: "x", count: 501),
                    filter: WorkoutLibraryFilter(
                        tags: .selected(tagIDs: [knownTagID, UUID()], match: .any)
                    )
                ),
                activeSmartCollectionID: collectionID,
                activeSmartCollectionModified: true,
                modifiedWorkingQuery: WorkoutLibrarySavedQuery(
                    searchText: "working"
                )
            ),
            heatmap: AppSessionHeatmapState(
                datePresetRaw: "bad",
                resolutionRaw: "bad",
                minimumWorkoutCount: 0
            ),
            comparison: AppSessionComparisonState(peerWorkoutID: peerID, distanceMeters: .nan),
            replay: AppSessionReplayState(
                workoutID: selectedID,
                elapsedSeconds: 500,
                playbackSpeed: 64
            )
        )
        let context = AppSessionValidationContext(
            workoutIDs: [selectedID, peerID],
            selectedWorkoutID: selectedID,
            smartCollectionIDs: [collectionID],
            tagIDs: [knownTagID],
            replayDuration: 120,
            comparisonDistanceLimit: 80
        )

        let result = AppSessionValidator.validate(snapshot, context: context)

        #expect(result.usedFallback)
        #expect(result.snapshot.destination == .allRuns)
        #expect(result.snapshot.workout.tabRaw == "Overview")
        #expect(result.snapshot.workout.mapDisplayModeRaw == "2D")
        #expect(result.snapshot.library.manualQuery.searchText.unicodeScalars.count == 500)
        #expect(
            result.snapshot.library.manualQuery.filter.tags == .selected(tagIDs: [knownTagID], match: .any)
        )
        #expect(result.snapshot.library.manualQuery.sort == .dateNewest)
        #expect(result.snapshot.library.activeSmartCollectionID == nil)
        #expect(result.snapshot.heatmap.datePresetRaw == "allTime")
        #expect(result.snapshot.heatmap.resolutionRaw == "standard")
        #expect(result.snapshot.heatmap.minimumWorkoutCount == 1)
        #expect(result.snapshot.comparison == nil)
        #expect(result.snapshot.replay?.elapsedSeconds == 120)
        #expect(result.snapshot.replay?.playbackSpeed == 1)
        #expect(result.issues.count >= 4)
    }

    @Test func testValidatorKeepsValidComparisonAndClampsDistance() {
        let selectedID = UUID()
        let peerID = UUID()
        let snapshot = AppSessionSnapshot(
            destination: .comparison,
            comparison: AppSessionComparisonState(peerWorkoutID: peerID, distanceMeters: 999),
            replay: AppSessionReplayState(workoutID: selectedID, elapsedSeconds: 10, playbackSpeed: 0.5)
        )

        let result = AppSessionValidator.validate(
            snapshot,
            context: AppSessionValidationContext(
                workoutIDs: [selectedID, peerID],
                selectedWorkoutID: selectedID,
                replayDuration: 100,
                comparisonDistanceLimit: 300
            )
        )

        #expect(result.snapshot.destination == .comparison)
        #expect(result.snapshot.comparison?.peerWorkoutID == peerID)
        #expect(result.snapshot.comparison?.distanceMeters == 300)
        #expect(result.snapshot.comparison?.alignmentModeRaw == ComparisonAlignmentMode.distance.rawValue)
        #expect(result.snapshot.replay?.playbackSpeed == 0.5)
        #expect(result.snapshot.replay?.elapsedSeconds != 0)
    }


    @Test func testInvalidAlignmentModeFallsBackToDistance() {
        let selectedID = UUID()
        let peerID = UUID()
        let snapshot = AppSessionSnapshot(
            destination: .comparison,
            comparison: AppSessionComparisonState(
                peerWorkoutID: peerID,
                distanceMeters: 100,
                alignmentModeRaw: "not-a-mode",
                alignedProgressMeters: 50
            )
        )
        let result = AppSessionValidator.validate(
            snapshot,
            context: AppSessionValidationContext(
                workoutIDs: [selectedID, peerID],
                selectedWorkoutID: selectedID,
                comparisonDistanceLimit: 200
            )
        )
        #expect(result.snapshot.comparison?.alignmentModeRaw == ComparisonAlignmentMode.distance.rawValue)
        #expect(result.usedFallback)
    }

    @Test func testValidatorRepairsInvalidHeatmapDateRangeAndMinimum() {
        let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
        let result = AppSessionValidator.validate(
            AppSessionSnapshot(
                heatmap: AppSessionHeatmapState(
                    datePresetRaw: "custom",
                    customStartDate: referenceDate.addingTimeInterval(100),
                    customEndDate: referenceDate.addingTimeInterval(-100),
                    minimumWorkoutCount: 4
                )
            ),
            context: AppSessionValidationContext(referenceDate: referenceDate)
        )

        #expect(result.usedFallback)
        #expect(result.snapshot.heatmap.datePresetRaw == "allTime")
        #expect(result.snapshot.heatmap.customStartDate == nil)
        #expect(result.snapshot.heatmap.customEndDate == nil)
        #expect(result.snapshot.heatmap.minimumWorkoutCount == 1)
    }

    @Test func testValidatorKeepsValidHeatmapRouteFilterAndDropsDangling() {
        let knownRouteGroupID = UUID()
        let keptResult = AppSessionValidator.validate(
            AppSessionSnapshot(
                heatmap: AppSessionHeatmapState(routeGroupID: knownRouteGroupID)
            ),
            context: AppSessionValidationContext(routeGroupIDs: [knownRouteGroupID])
        )
        #expect(!keptResult.usedFallback)
        #expect(keptResult.snapshot.heatmap.routeGroupID == knownRouteGroupID)

        let danglingResult = AppSessionValidator.validate(
            AppSessionSnapshot(
                heatmap: AppSessionHeatmapState(routeGroupID: UUID())
            ),
            context: AppSessionValidationContext(routeGroupIDs: [knownRouteGroupID])
        )
        #expect(danglingResult.usedFallback)
        #expect(danglingResult.snapshot.heatmap.routeGroupID == nil)
    }


    @Test func testFileStoreSavesAndLoadsAtomically() async throws {
        let store = FileAppSessionStore(rootURL: tempDir)
        let snapshot = AppSessionSnapshot(
            destination: .personalHeatmap,
            heatmap: AppSessionHeatmapState(
                datePresetRaw: "last30Days",
                customStartDate: Date(timeIntervalSince1970: 100),
                customEndDate: Date(timeIntervalSince1970: 200),
                resolutionRaw: "broad",
                minimumWorkoutCount: 2
            )
        )

        try await store.save(snapshot)

        #expect(FileManager.default.fileExists(
            atPath: tempDir.appendingPathComponent("session.json").path
        ))
        let loaded = await store.load()
        #expect(loaded == snapshot)
    }

    @Test func testFileStoreReplacesAnExistingSnapshot() async throws {
        let store = FileAppSessionStore(rootURL: tempDir)
        let first = AppSessionSnapshot(destination: .allRuns)
        let second = AppSessionSnapshot(destination: .personalHeatmap)

        try await store.save(first)
        try await store.save(second)

        let loaded = await store.load()
        #expect(loaded == second)
        let temporaryFiles = try FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "tmp" }
        #expect(temporaryFiles.isEmpty)
    }

    @Test func testFileStoreRejectsOversizedSnapshot() async {
        let store = FileAppSessionStore(rootURL: tempDir, maxFileBytes: 32)

        do {
            try await store.save(AppSessionSnapshot())
            Issue.record("Expected the bounded store to reject the snapshot.")
        } catch FileAppSessionStoreError.tooLarge(let limit) {
            #expect(limit == 32)
        } catch {
            Issue.record("Unexpected store error: \(error)")
        }
    }

    @Test func testFileStoreTreatsMalformedDataAsMissing() async throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try Data("{not-json".utf8).write(
            to: tempDir.appendingPathComponent("session.json"),
            options: .atomic
        )

        let store = FileAppSessionStore(rootURL: tempDir)

        let loaded = await store.load()
        #expect(loaded == nil)
    }
}

@MainActor
@Suite struct LibraryRootOverrideTests {

    @Test func testOverrideRedirectsTheLibraryRoot() {
        let root = ContentView.libraryRoot(
            environment: ["RUNPLAY_LIBRARY_ROOT": "/tmp/runplay-check"]
        )
        #expect(root.path == "/tmp/runplay-check")
    }

    @Test func testOverrideWinsOverTheReleaseAndDebugFolders() throws {
        let fallback = ContentView.libraryRoot(environment: [:])
        let release = fallback.deletingLastPathComponent()
            .appendingPathComponent("RunPlayStudio", isDirectory: true)
        // Naming either default folder is how a Debug build is pointed at it.
        for folder in [release, fallback] {
            let root = ContentView.libraryRoot(environment: ["RUNPLAY_LIBRARY_ROOT": folder.path])
            #expect(root.path == folder.path)
        }
    }

    @Test func testAbsentOrBlankOverrideFallsBackToTheDebugFolder() {
        let fallback = ContentView.libraryRoot(environment: [:])
        // Tests build as Debug, which has its own folder.
        #expect(fallback.path.hasSuffix("/Application Support/RunPlayStudio-Debug"))
        // A blank value is an unset variable, not a request to use "".
        let blank = ContentView.libraryRoot(environment: ["RUNPLAY_LIBRARY_ROOT": "   "])
        #expect(blank.path == fallback.path)
    }
}
