import Foundation
import Synchronization
import Testing
@testable import RunPlayCore

/// "Correct new imports": each FIT session is corrected before it is staged,
/// the report rows carry the record, and a correction that cannot finish
/// never fails the import: `apply` returns no record, and the import saves a
/// session without a record exactly as imported.
@Suite final class DEMImportElevationCorrectionTests {
    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DEMImportElevationCorrectionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test func testSessionsAreCorrectedBeforeTheyAreSaved() async throws {
        let source = FlatDEMTiles(height: 42)
        let (report, store) = try await importTwoSessions(
            correction: DEMImportElevationCorrection(source: source)
        )

        #expect(report.importedCount == 2)
        #expect(source.requests.count == 2, "one tile request per session")
        for item in report.items {
            let record = try #require(item.elevationCorrection, Comment(rawValue: item.sessionName))
            #expect(record.outcome == .applied)
            let saved = try store.loadWorkout(id: try #require(item.importedWorkoutID))
            // The library stores whole-second dates, so compare the rest.
            #expect(saved.demElevationCorrection?.coverage == record.coverage)
            #expect(saved.demElevationCorrection?.tileSet == source.tileSet)
            #expect(saved.routePoints.allSatisfy { $0.demAltitudeMeters == 42 })
            #expect(
                record.coverage.replacedRecordedPointCount == saved.routePoints.count,
                "the fixture's altitude comes from an unstated sensor"
            )
        }
    }

    @Test func testImportsWithoutACorrectionAreUnchanged() async throws {
        let (report, store) = try await importTwoSessions(correction: nil)

        #expect(report.importedCount == 2)
        for item in report.items {
            #expect(item.elevationCorrection == nil)
            #expect(try store.loadWorkout(id: try #require(item.importedWorkoutID)).demElevationCorrection == nil)
        }
    }

    // MARK: - Helpers

    private func importTwoSessions(
        correction: DEMImportElevationCorrection?
    ) async throws -> (FITSessionBatchImportReport, SwiftDataWorkoutLibraryStore) {
        let url = tempDir.appendingPathComponent("two-sessions.fit")
        try FITMultiSessionFixtureBuilder.twoSequentialRuns().write(to: url, options: .atomic)
        let service = FITSessionImportService(digest: CryptoKitContentDigest())
        let scan = try await service.scanFITFile(at: url, existingWorkouts: []) { _ in }
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))

        let report = try await service.importSessions(
            FITSessionImportSelection(
                selectedCandidateIDs: scan.candidates.map(\.providerActivityID),
                candidates: scan.candidates
            ),
            from: url,
            existingWorkouts: [],
            storeActor: WorkoutLibraryStoreActor(store: store),
            elevationCorrection: correction
        )
        return (report, store)
    }
}

/// Every requested tile, every height the same; records each request.
private final class FlatDEMTiles: DEMTileSource, Sendable {
    let tileSet = DEMTileSetIdentity(
        folderID: UUID(uuidString: "6A1D1C0E-8E43-4C8B-9D6E-2B7A1C5D9E04")!, zoom: 12, tileSize: 32
    )
    private let height: Float
    private let recordedRequests = Mutex<[[DEMTileKey]]>([])

    private(set) var requests: [[DEMTileKey]] {
        get { recordedRequests.withLock { $0 } }
        set { recordedRequests.withLock { $0 = newValue } }
    }

    init(height: Float) { self.height = height }

    func loadTiles(_ keys: [DEMTileKey], isCancelled: @Sendable () -> Bool) throws -> DEMTileLoadResult {
        recordedRequests.withLock { $0.append(keys) }
        var result = DEMTileLoadResult()
        result.tiles = keys.map {
            DEMDecodedTile(key: $0, heightsMeters: Array(repeating: height, count: tileSet.tileSize * tileSet.tileSize))
        }
        return result
    }
}
