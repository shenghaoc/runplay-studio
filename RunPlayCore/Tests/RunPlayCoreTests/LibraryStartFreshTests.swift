import Foundation
import SwiftData
import Testing
@testable import RunPlayCore

/// Moving a library that cannot be loaded aside, and starting with an empty one.
@Suite final class LibraryStartFreshTests {
    private let root: URL
    private let store: SwiftDataWorkoutLibraryStore
    private let garbage = Data(repeating: 0x5A, count: 8_192)

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryStartFreshTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = SwiftDataWorkoutLibraryStore(rootURL: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ data: Data, to name: String) throws {
        try data.write(to: root.appendingPathComponent(name))
    }

    private func contents(of folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Every file under the library folder with its bytes.
    private func snapshot() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            files[path] = (try? Data(contentsOf: root.appendingPathComponent(path))) ?? Data()
        }
        return files
    }

    private static func isEmptyLibrary(_ result: WorkoutLibraryLoadResult) -> Bool {
        if case .demos(errorMessage: nil, _, libraryExists: false) = result { return true }
        return false
    }

    @Test func testAnUnopenableLibraryIsMovedAndANewOneSaves() async throws {
        try write(garbage, to: "Library.store")
        try write(Data("log".utf8), to: "Library.store-wal")
        try write(Data("settings".utf8), to: "elevation-settings.json")
        let support = root.appendingPathComponent(".Library_SUPPORT/_EXTERNAL_DATA")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("run".utf8).write(to: support.appendingPathComponent("A"))
        let actor = WorkoutLibraryStoreActor(store: store)
        let folder = actor.unusedFolderForOldLibrary()

        #expect(Self.isEmptyLibrary(try await actor.startFresh(movingOldLibraryTo: folder)))

        #expect(try Data(contentsOf: folder.appendingPathComponent("Library.store")) == garbage)
        #expect(try Data(contentsOf: folder.appendingPathComponent("Library.store-wal")) == Data("log".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent(".Library_SUPPORT/_EXTERNAL_DATA/A")) == Data("run".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("elevation-settings.json")) == Data("settings".utf8))
        let workout = RunWorkout(source: .gpx)
        try await actor.addWorkout(workout, select: true)
        #expect(try SwiftDataWorkoutLibraryStore(rootURL: root).savedState().workoutIDs == [workout.id])
    }

    @Test func testASecondMoveGetsItsOwnFolder() async throws {
        let actor = WorkoutLibraryStoreActor(store: store)
        try write(garbage, to: "Library.store")
        let first = actor.unusedFolderForOldLibrary()
        _ = try await actor.startFresh(movingOldLibraryTo: first)

        for name in try contents(of: root) where name.hasPrefix("Library.store") {
            try FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
        let other = Data(repeating: 0x21, count: 8_192)
        try write(other, to: "Library.store")
        let reopened = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: root))
        let second = reopened.unusedFolderForOldLibrary()
        #expect(second != first)
        // A folder that exists is refused, not overwritten.
        await #expect(throws: WorkoutLibraryError.self) { _ = try await reopened.startFresh(movingOldLibraryTo: first) }
        _ = try await reopened.startFresh(movingOldLibraryTo: second)

        #expect(try Data(contentsOf: first.appendingPathComponent("Library.store")) == garbage)
        #expect(try Data(contentsOf: second.appendingPathComponent("Library.store")) == other)
    }

    @Test func testAFailedMovePutsEverythingBack() async throws {
        try write(garbage, to: "Library.store")
        try write(Data("log".utf8), to: "Library.store-wal")
        let before = try snapshot()
        // A locked file cannot be moved. The log is moved before the store.
        let path = root.appendingPathComponent("Library.store").path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        let actor = WorkoutLibraryStoreActor(store: store)

        await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.startFresh(movingOldLibraryTo: actor.unusedFolderForOldLibrary())
        }

        #expect(try snapshot() == before)
    }

    /// The app ended after some, or all, of the files were moved and before
    /// the folder had its final name.
    @Test(arguments: [
        ["Library.store-wal", "Library.store-shm"],
        ["Library.store-wal", "Library.store-shm", "Library.store"],
    ])
    func testAnInterruptedMoveIsUndoneBeforeTheStoreIsOpened(movedFiles: [String]) async throws {
        let workout = RunWorkout(source: .gpx)
        // In a process of its own, whose end closes the files.
        await #expect(processExitsWith: .success) { [root = root as URL, workout = workout as RunWorkout] in
            try SwiftDataWorkoutLibraryStore(rootURL: root)
                .save(WorkoutLibraryState(workoutIDs: [workout.id]), writing: [workout])
        }
        let unfinished = root.appendingPathComponent(".Library_MOVING")
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: false)
        for name in movedFiles {
            try FileManager.default.moveItem(
                at: root.appendingPathComponent(name), to: unfinished.appendingPathComponent(name)
            )
        }

        #expect(try store.savedState().workoutIDs == [workout.id])
        #expect(try store.loadWorkout(id: workout.id).id == workout.id)
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))
    }

    /// A file that cannot go back blocks the store, and nothing is replaced.
    @Test func testAnInterruptedMoveThatCannotBeUndoneBlocksTheLibrary() async throws {
        try write(garbage, to: "Library.store")
        try write(Data("new log".utf8), to: "Library.store-wal")
        let unfinished = root.appendingPathComponent(".Library_MOVING")
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: false)
        try write(Data("old log".utf8), to: ".Library_MOVING/Library.store-wal")
        let before = try snapshot()

        #expect(throws: WorkoutLibraryError.self) { try store.loadLibrary() }
        let actor = WorkoutLibraryStoreActor(store: store)
        await #expect(throws: WorkoutLibraryError.self) {
            _ = try await actor.startFresh(movingOldLibraryTo: actor.unusedFolderForOldLibrary())
        }

        #expect(try snapshot() == before)
    }

    @Test func testALibraryThatLoadsOnTheSecondTryIsNotMoved() async throws {
        let workout = RunWorkout(source: .gpx)
        try store.save(WorkoutLibraryState(workoutIDs: [workout.id]), writing: [workout])
        let actor = WorkoutLibraryStoreActor(store: store)
        let folder = actor.unusedFolderForOldLibrary()

        guard case .workouts(let runs, _, _, _, _) = try await actor.startFresh(movingOldLibraryTo: folder) else {
            Issue.record("Expected the library"); return
        }
        #expect(runs.map(\.id) == [workout.id])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// SwiftData opens this store, but its content cannot be read. The open
    /// files are closed first, so the new library does not touch the old one.
    ///
    /// As in the app, the library was damaged by an earlier process, and the
    /// process that moves it has no other container. SwiftData holds a
    /// container for a moment after a save to its store, and also while it
    /// frees another container, such as one of a suite that runs in parallel.
    @Test func testAStoreThatOpensButCannotBeLoadedIsMoved() async throws {
        let workout = RunWorkout(source: .gpx)
        await #expect(processExitsWith: .success) { [root = root as URL, workout = workout as RunWorkout] in
            let store = SwiftDataWorkoutLibraryStore(rootURL: root)
            let collection = WorkoutSmartCollection(name: "Long runs", query: WorkoutLibrarySavedQuery())
            try store.save(
                WorkoutLibraryState(workoutIDs: [workout.id], smartCollections: [collection]), writing: [workout]
            )
            let context = try store.makeContext()
            try #require(try context.fetch(FetchDescriptor<SmartCollectionRecord>()).first).query = Data("{".utf8)
            try context.save()
        }
        await #expect(processExitsWith: .success) { [root = root as URL, workout = workout as RunWorkout] in
            let store = SwiftDataWorkoutLibraryStore(rootURL: root)
            let actor = WorkoutLibraryStoreActor(store: store)
            let folder = actor.unusedFolderForOldLibrary()

            #expect(LibraryStartFreshTests.isEmptyLibrary(try await actor.startFresh(movingOldLibraryTo: folder)))
            let added = RunWorkout(source: .gpx)
            try await actor.addWorkout(added, select: true)

            #expect(try store.savedState().workoutIDs == [added.id])
            #expect(try SwiftDataWorkoutLibraryStore(rootURL: folder).loadWorkout(id: workout.id).id == workout.id)
        }
    }

    @Test func testAStoreInUseIsNotMoved() throws {
        let workout = RunWorkout(source: .gpx)
        try store.save(WorkoutLibraryState(workoutIDs: [workout.id]), writing: [workout])
        let folder = store.unusedFolderForOldLibrary()
        let context = try store.makeContext()
        withExtendedLifetime(context) {
            _ = #expect(throws: WorkoutLibraryError.self) { try store.moveAside(to: folder) }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try store.savedState().workoutIDs == [workout.id])
    }
}
