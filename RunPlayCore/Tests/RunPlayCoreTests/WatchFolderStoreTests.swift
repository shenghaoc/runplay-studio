import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WatchFolderStoreTests {

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WatchFolderStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeSnapshot() -> FileWatchFolderStore.WatchFolderStoreSnapshot {
        let folderID = UUID()
        let folder = WatchFolderConfiguration(
            id: folderID,
            displayName: "Garmin",
            bookmarkData: Data([0x01, 0x02, 0x03]),
            defaultTagName: "watch",
            isPaused: false
        )
        let state = WatchFolderState(
            folderID: folderID,
            ledger: [
                WatchFolderLedgerEntry(
                    contentSHA256: String(repeating: "a", count: 64),
                    fileName: "run.gpx",
                    outcome: .imported,
                    processedAt: Date(timeIntervalSince1970: 1_700_000_000)
                )
            ],
            pendingReview: [
                String(repeating: "b", count: 64): WatchFolderPendingReviewEntry(
                    filePath: "/tmp/run.fit",
                    fileName: "run.fit",
                    queuedAt: Date(timeIntervalSince1970: 1_700_000_001)
                )
            ]
        )
        return FileWatchFolderStore.WatchFolderStoreSnapshot(
            folders: [folder],
            states: [state]
        )
    }

    @Test func testMissingFileLoadsMissing() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WatchFolderStore-\(UUID().uuidString)")
        let store = FileWatchFolderStore(rootURL: directory)
        #expect(store.load() == .missing)
        #expect(store.loadOrEmpty() == FileWatchFolderStore.WatchFolderStoreSnapshot())
    }

    @Test func testRoundTripPersistsFoldersAndState() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileWatchFolderStore(rootURL: directory)

        let snapshot = makeSnapshot()
        try store.save(snapshot)

        guard case .loaded(let loaded) = store.load() else {
            Issue.record("Expected loaded outcome"); return
        }
        #expect(loaded.folders == snapshot.folders)
        #expect(loaded.states == snapshot.states)
    }

    @Test func testTagNameNormalisationTrimsAndDropsControlCharacters() {
        #expect(WatchFolderConfiguration.normalizedTagName("  Garmin  ") == "Garmin")
        #expect(WatchFolderConfiguration.normalizedTagName("Long\tRuns\n") == "LongRuns")
        #expect(WatchFolderConfiguration.normalizedTagName(" \t\n ") == "")
        #expect(WatchFolderConfiguration.normalizedTagName("Easy runs") == "Easy runs")
    }



    @Test func testCorruptFileFallsBackToEmpty() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileWatchFolderStore(rootURL: directory)
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("watch-folders.json"))

        #expect(store.load() == .corrupt)
        #expect(store.loadOrEmpty() == FileWatchFolderStore.WatchFolderStoreSnapshot())
    }


}
