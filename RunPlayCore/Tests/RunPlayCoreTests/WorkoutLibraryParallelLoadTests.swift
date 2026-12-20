import Foundation
import Testing
@testable import RunPlayCore

/// `loadLibrary` decodes workout files concurrently. These tests hold it to
/// what a serial load produces.
///
/// Serialized: a held read blocks a cooperative thread until its test releases
/// it, so two held reads at once could starve the pool.
@Suite(.serialized) final class WorkoutLibraryParallelLoadTests {

    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParallelLoadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(index: Int) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
        let longitude: Double = -122 + Double(index) * 0.01
        let points: [RoutePoint] = (0..<60).map { (i: Int) -> RoutePoint in
            let step = Double(i)
            let latitude: Double = 37 + step * 0.0002
            let altitude: Double = 100 + Double(i % 7)
            return RoutePoint(
                timestamp: start.addingTimeInterval(step * 10),
                latitude: latitude,
                longitude: longitude,
                altitudeMeters: altitude,
                distanceFromStartMeters: step * 22,
                elapsedSeconds: step * 10
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Run \(index)", startDate: start),
            source: .gpx,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 1_300, totalElapsedSeconds: 590)
        )
    }

    /// Twelve workouts, including a corrupt file and a missing one.
    private func makeSourceLibrary() throws -> (url: URL, ids: [UUID]) {
        let url = root.appendingPathComponent("source")
        let store = FileWorkoutLibraryStore(rootURL: url)
        var ids: [UUID] = []
        for index in 0..<12 {
            let workout = makeWorkout(index: index)
            try store.saveWorkout(workout)
            ids.append(workout.id)
        }
        try Data("not a workout".utf8).write(to: file(ids[3], in: url))
        try FileManager.default.removeItem(at: file(ids[7], in: url))
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: ids, selectedWorkoutID: ids[5]))
        return (url, ids)
    }

    private func file(_ id: UUID, in library: URL) -> URL {
        library.appendingPathComponent("workouts/\(id.uuidString).json")
    }

    private func copy(_ library: URL, as name: String) throws -> URL {
        let destination = root.appendingPathComponent(name)
        try FileManager.default.copyItem(at: library, to: destination)
        return destination
    }

    /// Every file of a library by relative path.
    private func contents(of library: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: library.path) {
            let url = library.appendingPathComponent(path)
            guard !url.hasDirectoryPath, let data = FileManager.default.contents(atPath: url.path) else {
                continue
            }
            files[path] = String(decoding: data, as: UTF8.self)
        }
        return files
    }

    private struct Loaded {
        var workouts: [String]
        var warning: String?
        var unloadable: [UUID]
        var files: [String: String]
    }

    private func load(_ library: URL, width: Int) async throws -> Loaded {
        let actor = WorkoutLibraryStoreActor(store: FileWorkoutLibraryStore(rootURL: library))
        let result = await actor.loadLibrary(decodeWidth: width)
        guard case .workouts(let workouts, _, _, let organization, let warning) = result else {
            Issue.record("Expected .workouts, got \(result)")
            throw CancellationError()
        }
        for workout in workouts {
            let opened = try await actor.loadWorkout(id: workout.id)
            #expect(WorkoutSummary(opened) == workout)
        }
        return Loaded(
            workouts: workouts.map { String(describing: $0) },
            warning: warning,
            unloadable: organization.unloadableWorkoutIDs,
            files: try contents(of: library)
        )
    }

    @Test func testConcurrentLoadMatchesSerialLoad() async throws {
        let source = try makeSourceLibrary()
        let original = try contents(of: source.url)

        let serial = try await load(copy(source.url, as: "serial"), width: 1)
        let concurrent = try await load(copy(source.url, as: "concurrent"), width: 4)

        #expect(serial.workouts.count == 10)
        #expect(concurrent.workouts == serial.workouts)
        #expect(concurrent.warning == serial.warning)
        #expect(concurrent.unloadable == [source.ids[3], source.ids[7]])
        #expect(concurrent.unloadable == serial.unloadable)
        #expect(concurrent.files == original)
        #expect(concurrent.files == serial.files)
    }


    @Test func testWorkoutStoredUnderAnotherManifestKeyIsUnloadable() async throws {
        let library = root.appendingPathComponent("mismatched")
        let store = FileWorkoutLibraryStore(rootURL: library)
        let valid = makeWorkout(index: 1)
        try store.saveWorkout(valid)
        let stored = makeWorkout(index: 2)
        try store.saveWorkout(stored)
        let misfiled = UUID()
        try FileManager.default.moveItem(
            at: file(stored.id, in: library),
            to: file(misfiled, in: library)
        )
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [valid.id, misfiled],
            selectedWorkoutID: misfiled
        ))
        let before = try contents(of: library)

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary(decodeWidth: 4)

        guard case .workouts(let workouts, let selectedID, _, let organization, let warning) = result else {
            Issue.record("Expected .workouts, got \(result)"); return
        }
        #expect(workouts.map(\.id) == [valid.id])
        #expect(selectedID == valid.id)
        #expect(organization.unloadableWorkoutIDs == [misfiled])
        #expect(warning?.contains("manifest key") == true)
        #expect(try contents(of: library) == before)
    }

    @Test func testManifestKeyMismatchFailsLibraryPassAndLeavesEmbeddedWorkoutsFileUnchanged() async throws {
        let library = root.appendingPathComponent("mismatched-pass")
        let store = FileWorkoutLibraryStore(rootURL: library)
        var valid = makeWorkout(index: 1)
        valid.personalRecords = WorkoutPersonalRecords(windows: [])
        try store.saveWorkout(valid)
        let validURL = file(valid.id, in: library)
        let validBytes = try Data(contentsOf: validURL)
        let otherKey = UUID()
        try validBytes.write(to: file(otherKey, in: library))
        try store.saveManifest(WorkoutLibraryManifest(
            workoutIDs: [valid.id, otherKey],
            selectedWorkoutID: valid.id
        ))

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.backfillPersonalRecords()

        #expect(result.failedCount == 1)
        #expect(result.skippedCount == 1)
        #expect(result.computedCount == 0)
        #expect(try Data(contentsOf: validURL) == validBytes)
    }

    /// Loads the library while `change` runs against it. The read of `heldID`
    /// has finished when `change` starts, and returns only after it ends.
    private func loadWhile(
        _ library: URL,
        holding heldID: UUID,
        change: (WorkoutLibraryStoreActor) async throws -> Void
    ) async throws -> [WorkoutSummary] {
        // The held read blocks one worker thread. The change needs another.
        if ProcessInfo.processInfo.activeProcessorCount < 2 {
            try Test.cancel("needs two worker threads")
        }
        let store = HeldReadStore(rootURL: library, holding: heldID)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        async let result = actor.loadLibrary(decodeWidth: 4)
        await store.waitUntilHeld()
        do {
            try await change(actor)
        } catch {
            store.releaseHeldRead()
            _ = await result
            throw error
        }
        store.releaseHeldRead()
        guard case .workouts(let workouts, _, _, _, _) = await result else {
            Issue.record("Expected .workouts")
            throw CancellationError()
        }
        return workouts
    }

    @Test func testWorkoutDeletedWhileDecodingIsNotReturned() async throws {
        let source = try makeSourceLibrary()
        let deleted = source.ids[0]

        let workouts = try await loadWhile(source.url, holding: deleted) { actor in
            _ = try await actor.deleteWorkout(id: deleted, newSelectedID: nil)
        }

        #expect(workouts.count == 9)
        #expect(!(workouts.contains { $0.id == deleted }))
    }

    @Test func testEditMadeWhileDecodingIsReturned() async throws {
        let source = try makeSourceLibrary()
        let edited = source.ids[0]

        let workouts = try await loadWhile(source.url, holding: edited) { actor in
            _ = try await actor.updateWorkoutMetadata(workoutID: edited, name: "Edited meanwhile", notes: nil)
        }

        #expect(workouts.first { $0.id == edited }?.metadata.name == "Edited meanwhile")
    }
}

/// A file store whose first read of one workout returns the file as it was,
/// then waits, so a test can change the library while a load is decoding.
private final class HeldReadStore: WorkoutLibraryPersisting, @unchecked Sendable {
    private let inner: FileWorkoutLibraryStore
    private let heldID: UUID
    private let lock = NSLock()
    private var claimed = false
    private let release = DispatchSemaphore(value: 0)
    private let heldEvents: AsyncStream<Void>
    private let heldContinuation: AsyncStream<Void>.Continuation

    init(rootURL: URL, holding heldID: UUID) {
        inner = FileWorkoutLibraryStore(rootURL: rootURL)
        self.heldID = heldID
        (heldEvents, heldContinuation) = AsyncStream<Void>.makeStream()
    }

    /// Returns once the read of the held workout has finished.
    func waitUntilHeld() async {
        for await _ in heldEvents { return }
    }

    func releaseHeldRead() {
        release.signal()
    }

    private func claimHold() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }

    func loadWorkout(id: UUID) throws -> RunWorkout {
        let workout = try inner.loadWorkout(id: id)
        if id == heldID, claimHold() {
            heldContinuation.yield()
            release.wait()
        }
        return workout
    }

    func loadManifest() throws -> WorkoutLibraryManifest { try inner.loadManifest() }
    func saveManifest(_ manifest: WorkoutLibraryManifest) throws { try inner.saveManifest(manifest) }
    func saveWorkout(_ workout: RunWorkout) throws { try inner.saveWorkout(workout) }
    func deleteWorkout(id: UUID) throws { try inner.deleteWorkout(id: id) }
    func workoutExists(id: UUID) -> Bool { inner.workoutExists(id: id) }
}
