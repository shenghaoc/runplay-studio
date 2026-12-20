import Foundation
import Testing
@testable import RunPlayCore

@Suite struct WatchFolderSupportTests {

    // MARK: - Bookmark round-trip

    @Test func testBookmarkRoundTripResolvesOriginalURL() throws {
        let store = SecurityScopedBookmarkStore()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Bookmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let bookmark = try store.createBookmark(for: directory)
        #expect(!bookmark.isEmpty)

        let resolved = try store.resolve(bookmark)
        #expect(
            resolved.url.resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path
        )
        // A freshly created bookmark should not be stale.
        #expect(!resolved.wasStale)
    }

    @Test func testResolveGarbageBookmarkDataThrows() throws {
        let store = SecurityScopedBookmarkStore()
        let error = #expect(throws: (any Error).self) {
            try store.resolve(Data([0x00, 0x01, 0x02, 0x03]))
        }
        if let error {
            #expect((error as? SecurityScopedBookmarkStore.BookmarkError) == .resolutionFailed)
        }
    }

    @Test func testCreateBookmarkForMissingFolderThrows() {
        let store = SecurityScopedBookmarkStore()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("Bookmark-missing-\(UUID().uuidString)")
        let error = #expect(throws: (any Error).self) {
            try store.createBookmark(for: missing)
        }
        if let error {
            #expect((error as? SecurityScopedBookmarkStore.BookmarkError) == .creationFailed)
        }
    }

    @Test func testScopedAccessStopsExactlyOnce() throws {
        let store = SecurityScopedBookmarkStore()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Bookmark-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let access = store.beginAccess(to: directory)
        #expect(access != nil)
        // Double stop must be safe; deinit stops again without crashing.
        access?.stop()
    }

    // MARK: - Resolution without UI or mounting (#181)

    /// A bookmark into a volume the user ejected must fail to resolve rather
    /// than mount the volume again.
    @Test func testEjectedDiskImageIsNotMountedAgainByResolution() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookmarkImage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let image = work.appendingPathComponent("watch.dmg")
        let volumeName = "RPBM\(UUID().uuidString.prefix(8))"
        guard (try? Self.hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", volumeName, image.path])) != nil else {
            try Test.cancel("hdiutil cannot create a disk image here")
        }
        let attached = try Self.hdiutil(["attach", "-nobrowse", image.path])
        let volume = URL(fileURLWithPath: "/Volumes/\(volumeName)")
        guard FileManager.default.fileExists(atPath: volume.path) else {
            _ = try? Self.hdiutil(["detach", "-force", volume.path])
            try Test.cancel("the disk image did not mount at /Volumes: \(attached)")
        }
        // Registered before anything below can throw, so a failed test never
        // leaves the image attached.
        defer { _ = try? Self.hdiutil(["detach", "-force", volume.path]) }
        let folder = volume.appendingPathComponent("Activities")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = SecurityScopedBookmarkStore()
        let bookmark = try store.createBookmark(for: folder)
        _ = try Self.hdiutil(["detach", "-force", volume.path])

        #expect(throws: (any Error).self) {
            try store.resolve(bookmark)
        }
        #expect(
            !FileManager.default.fileExists(atPath: volume.path),
            "resolving a bookmark must not mount an ejected volume"
        )
    }

    private static func hdiutil(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "hdiutil", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: output])
        }
        return output
    }

    // MARK: - Directory watcher

    @Test func testDirectoryWatcherDeliversEventOnFileCreation() async throws {
        let watcher = DispatchSourceDirectoryWatcher()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let (events, fired) = AsyncStream<Void>.makeStream()
        let handle = watcher.start(directoryURL: directory) {
            fired.yield()
        }
        #expect(handle != nil)
        defer { handle?.cancel() }

        // Create a file after the watch is live. The poll-remains-authoritative
        // design means a missed event is tolerable, but on a healthy local
        // filesystem the .write event fires promptly.
        try Data("<gpx/>".utf8).write(to: directory.appendingPathComponent("run.gpx"))

        let delivered = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in events { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(delivered, "watcher fired")
    }
}
