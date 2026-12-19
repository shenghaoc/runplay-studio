import XCTest
@testable import RunPlayCore

/// `loadLibrary` decodes workout files concurrently. These tests hold it to
/// what a serial load produces.
final class WorkoutLibraryParallelLoadTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ParallelLoadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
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

    /// Twelve workouts: current ones, ones due either upgrade, a corrupt file
    /// and a missing one.
    private func makeSourceLibrary() throws -> (url: URL, ids: [UUID]) {
        let url = root.appendingPathComponent("source")
        let store = FileWorkoutLibraryStore(rootURL: url)
        var ids: [UUID] = []
        for index in 0..<12 {
            var workout = makeWorkout(index: index)
            if index % 4 == 1 {
                workout.normalizationVersion = RunWorkout.legacyNormalizationVersion
            } else if index % 4 == 2 {
                workout.analysisVersion = RunWorkout.legacyAnalysisVersion
            }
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
    private func contents(of library: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: library.path) {
            let url = library.appendingPathComponent(path)
            guard !url.hasDirectoryPath, let data = FileManager.default.contents(atPath: url.path) else {
                continue
            }
            files[path] = data
        }
        return files
    }

    private struct Loaded {
        var ids: [UUID]
        var warning: String?
        var unloadable: [UUID]
        var commits: [UUID: Int]
        var files: [String: Data]
    }

    private func load(_ library: URL, width: Int) async throws -> Loaded {
        let store = CountingCommitStore(rootURL: library)
        let actor = WorkoutLibraryStoreActor(persistenceOnlyStore: store)
        let result = await actor.loadLibrary(decodeWidth: width)
        guard case .workouts(let workouts, _, _, let organization, let warning) = result else {
            XCTFail("Expected .workouts, got \(result)")
            throw CancellationError()
        }
        for workout in workouts {
            let opened = try await actor.loadWorkout(id: workout.id)
            XCTAssertEqual(WorkoutSummary(opened), workout)
        }
        return Loaded(
            ids: workouts.map(\.id),
            warning: warning,
            unloadable: organization.unloadableWorkoutIDs,
            commits: store.commits,
            files: try contents(of: library)
        )
    }

    /// A parallel load upgrades the same workouts as a serial one, each
    /// exactly once, and leaves the same library. Distances are not compared:
    /// Core Location's `distance(from:)` can differ by about 1e-5 relative
    /// depending on the order of earlier calls, and the distance tests cover
    /// accuracy.
    func testConcurrentLoadMatchesSerialLoad() async throws {
        let source = try makeSourceLibrary()
        let original = try contents(of: source.url)
        let outdated = [1, 2, 5, 6, 9, 10].map { source.ids[$0] }

        let serial = try await load(copy(source.url, as: "serial"), width: 1)
        let concurrentURL = try copy(source.url, as: "concurrent")
        let concurrent = try await load(concurrentURL, width: 4)
        let written = FileWorkoutLibraryStore(rootURL: concurrentURL)

        XCTAssertEqual(serial.ids.count, 10)
        XCTAssertEqual(concurrent.ids, serial.ids)
        XCTAssertEqual(concurrent.warning, serial.warning)
        XCTAssertEqual(concurrent.unloadable, [source.ids[3], source.ids[7]])
        XCTAssertEqual(concurrent.unloadable, serial.unloadable)
        XCTAssertEqual(serial.commits, Dictionary(uniqueKeysWithValues: outdated.map { ($0, 1) }))
        XCTAssertEqual(concurrent.commits, serial.commits, "each outdated workout is saved exactly once")
        XCTAssertEqual(Set(concurrent.files.keys), Set(serial.files.keys))
        for (path, data) in concurrent.files {
            let id = source.ids.first { path == "workouts/\($0.uuidString).json" }
            guard let id, outdated.contains(id) else {
                XCTAssertEqual(data, serial.files[path], "\(path) is unchanged")
                XCTAssertEqual(data, original[path], "\(path) is unchanged")
                continue
            }
            let workout = try written.loadWorkout(id: id)
            XCTAssertEqual(workout.id, id)
            XCTAssertEqual(workout.normalizationVersion, RunWorkout.currentNormalizationVersion)
            XCTAssertEqual(workout.analysisVersion, RunWorkout.currentAnalysisVersion)
            XCTAssertNotEqual(data, original[path], "\(path) was rewritten")
        }
    }

    /// A file whose snapshot carries another workout's ID is upgraded under
    /// that ID, which replaces the other workout's file. A serial load reads
    /// the replacement when it reaches that workout, so a prefetched copy of
    /// the old file must not be returned.
    func testUpgradeThatReplacesALaterFileIsReadBack() async throws {
        let url = root.appendingPathComponent("replaced")
        let store = FileWorkoutLibraryStore(rootURL: url)
        var legacy = makeWorkout(index: 3)
        legacy.normalizationVersion = RunWorkout.legacyNormalizationVersion
        try store.saveWorkout(legacy)
        let misfiled = UUID()
        try FileManager.default.copyItem(at: file(legacy.id, in: url), to: file(misfiled, in: url))

        // The file under `legacy.id` now holds a different, current workout.
        let current = makeWorkout(index: 5)
        try store.saveWorkout(current)
        let currentJSON = try Data(contentsOf: file(current.id, in: url))
        try FileManager.default.removeItem(at: file(current.id, in: url))
        let relabeled = String(decoding: currentJSON, as: UTF8.self)
            .replacingOccurrences(of: current.id.uuidString, with: legacy.id.uuidString)
        try Data(relabeled.utf8).write(to: file(legacy.id, in: url))
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: [misfiled, legacy.id], selectedWorkoutID: nil))

        let actor = WorkoutLibraryStoreActor(store: store)
        let result = await actor.loadLibrary(decodeWidth: 4)

        guard case .workouts(let workouts, _, _, _, _) = result else {
            return XCTFail("Expected .workouts, got \(result)")
        }
        XCTAssertEqual(workouts.map(\.metadata.name), ["Run 3", "Run 3"])
    }

    /// Loads the library while `change` runs against it. The read of `heldID`
    /// has finished when `change` starts, and returns only after it ends.
    private func loadWhile(
        _ library: URL,
        holding heldID: UUID,
        change: (WorkoutLibraryStoreActor) async throws -> Void
    ) async throws -> [WorkoutSummary] {
        // The held read blocks one worker thread. The change needs another.
        try XCTSkipIf(ProcessInfo.processInfo.activeProcessorCount < 2, "needs two worker threads")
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
            XCTFail("Expected .workouts")
            throw CancellationError()
        }
        return workouts
    }

    func testWorkoutDeletedWhileDecodingIsNotReturned() async throws {
        let source = try makeSourceLibrary()
        let deleted = source.ids[0]

        let workouts = try await loadWhile(source.url, holding: deleted) { actor in
            _ = try await actor.deleteWorkout(id: deleted, newSelectedID: nil)
        }

        XCTAssertEqual(workouts.count, 9)
        XCTAssertFalse(workouts.contains { $0.id == deleted })
    }

    func testEditMadeWhileDecodingIsReturned() async throws {
        let source = try makeSourceLibrary()
        let edited = source.ids[0]

        let workouts = try await loadWhile(source.url, holding: edited) { actor in
            _ = try await actor.updateWorkoutMetadata(workoutID: edited, name: "Edited meanwhile", notes: nil)
        }

        XCTAssertEqual(workouts.first { $0.id == edited }?.metadata.name, "Edited meanwhile")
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

/// A file store that counts each workout save it commits.
private final class CountingCommitStore: WorkoutLibraryPersisting, @unchecked Sendable {
    private let inner: FileWorkoutLibraryStore
    private let lock = NSLock()
    private var counts: [UUID: Int] = [:]

    init(rootURL: URL) {
        inner = FileWorkoutLibraryStore(rootURL: rootURL)
    }

    var commits: [UUID: Int] {
        lock.withLock { counts }
    }

    private func count(_ id: UUID) {
        lock.withLock { counts[id, default: 0] += 1 }
    }

    func prepareWorkoutSave(_ workout: RunWorkout) throws -> PreparedWorkoutSave {
        try inner.prepareWorkoutSave(workout)
    }

    func commitPreparedWorkoutSave(_ save: PreparedWorkoutSave) throws {
        try inner.commitPreparedWorkoutSave(save)
        count(save.workoutID)
    }

    func saveWorkout(_ workout: RunWorkout) throws {
        try inner.saveWorkout(workout)
        count(workout.id)
    }

    func loadWorkout(id: UUID) throws -> RunWorkout { try inner.loadWorkout(id: id) }
    func loadManifest() throws -> WorkoutLibraryManifest { try inner.loadManifest() }
    func saveManifest(_ manifest: WorkoutLibraryManifest) throws { try inner.saveManifest(manifest) }
    func deleteWorkout(id: UUID) throws { try inner.deleteWorkout(id: id) }
    func workoutExists(id: UUID) -> Bool { inner.workoutExists(id: id) }
}
