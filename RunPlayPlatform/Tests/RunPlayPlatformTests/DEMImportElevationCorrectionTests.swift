import Foundation
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// "Correct new imports": each FIT session is corrected before it is staged,
/// the report rows carry the record, and a correction that cannot finish
/// never fails the import: `apply` returns no record, and the import saves a
/// session without a record exactly as imported.
final class DEMImportElevationCorrectionTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DEMImportElevationCorrectionTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testSessionsAreCorrectedBeforeTheyAreSaved() async throws {
        let source = FlatDEMTiles(height: 42)
        let (report, store) = try await importTwoSessions(
            correction: DEMImportElevationCorrection(source: source)
        )

        XCTAssertEqual(report.importedCount, 2)
        XCTAssertEqual(source.requests.count, 2, "one tile request per session")
        for item in report.items {
            let record = try XCTUnwrap(item.elevationCorrection, item.sessionName)
            XCTAssertEqual(record.outcome, .applied)
            let saved = try store.loadWorkout(id: try XCTUnwrap(item.importedWorkoutID))
            // The library stores whole-second dates, so compare the rest.
            XCTAssertEqual(saved.demElevationCorrection?.coverage, record.coverage)
            XCTAssertEqual(saved.demElevationCorrection?.tileSet, source.tileSet)
            XCTAssertTrue(saved.routePoints.allSatisfy { $0.demAltitudeMeters == 42 })
            XCTAssertEqual(
                record.coverage.replacedRecordedPointCount,
                saved.routePoints.count,
                "the fixture's altitude comes from an unstated sensor"
            )
        }
    }

    func testImportsWithoutACorrectionAreUnchanged() async throws {
        let (report, store) = try await importTwoSessions(correction: nil)

        XCTAssertEqual(report.importedCount, 2)
        for item in report.items {
            XCTAssertNil(item.elevationCorrection)
            XCTAssertNil(try store.loadWorkout(id: try XCTUnwrap(item.importedWorkoutID)).demElevationCorrection)
        }
    }

    // MARK: - Helpers

    private func importTwoSessions(
        correction: DEMImportElevationCorrection?
    ) async throws -> (FITSessionBatchImportReport, FileWorkoutLibraryStore) {
        let url = tempDir.appendingPathComponent("two-sessions.fit")
        try FITMultiSessionFixtureBuilder.twoSequentialRuns().write(to: url, options: .atomic)
        let service = FITSessionImportService(digest: CryptoKitContentDigest())
        let scan = try await service.scanFITFile(at: url, existingWorkouts: []) { _ in }
        let store = FileWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library"))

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
private final class FlatDEMTiles: DEMTileSource, @unchecked Sendable {
    let tileSet = DEMTileSetIdentity(
        folderID: UUID(uuidString: "6A1D1C0E-8E43-4C8B-9D6E-2B7A1C5D9E04")!, zoom: 12, tileSize: 32
    )
    private let height: Float
    private(set) var requests: [[DEMTileKey]] = []

    init(height: Float) { self.height = height }

    func loadTiles(_ keys: [DEMTileKey], isCancelled: @Sendable () -> Bool) throws -> DEMTileLoadResult {
        requests.append(keys)
        var result = DEMTileLoadResult()
        result.tiles = keys.map {
            DEMDecodedTile(key: $0, heightsMeters: Array(repeating: height, count: tileSet.tileSize * tileSet.tileSize))
        }
        return result
    }
}
