import Foundation
import Testing
@testable import RunPlayCore
@testable import RunPlayStudio

/// The index that `RunSpotlightIndexer` writes to, held in memory.
private actor FakeRunIndex: RunSearchIndex {
    enum Write: Equatable {
        case replaceAll(names: [String])
        case update(indexing: [String], deleting: [UUID])
    }

    private(set) var runs: [UUID: RunEntity] = [:]
    private(set) var state: Data?
    private(set) var writes: [Write] = []
    private var failuresLeft = 0

    func failNextWrites(_ count: Int) {
        failuresLeft = count
    }

    func setState(_ state: Data?) {
        self.state = state
    }

    private func failIfAsked() throws {
        guard failuresLeft > 0 else { return }
        failuresLeft -= 1
        throw CocoaError(.fileWriteUnknown)
    }

    func lastState() async throws -> Data? {
        state
    }

    func replaceAll(with runs: [RunEntity], state: Data) async throws {
        try failIfAsked()
        writes.append(.replaceAll(names: runs.map(\.name).sorted()))
        self.runs = Dictionary(uniqueKeysWithValues: runs.map { ($0.id, $0) })
        self.state = state
    }

    func update(indexing: [RunEntity], deleting: [UUID], expectedState: Data, state: Data) async throws {
        try failIfAsked()
        guard expectedState == self.state else { throw CocoaError(.fileWriteUnknown) }
        writes.append(.update(indexing: indexing.map(\.name).sorted(), deleting: deleting))
        for id in deleting { runs[id] = nil }
        for run in indexing { runs[run.id] = run }
        self.state = state
    }

    /// Returns when `condition` holds for the indexed names, or after 5 s.
    func waitForNames(_ names: Set<String>) async -> Bool {
        for _ in 0..<500 {
            if Set(runs.values.map(\.name)) == names { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

@Suite final class RunSpotlightIndexerTests {
    private let root: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RunSpotlightIndexerTests-\(UUID())")
        store = SwiftDataWorkoutLibraryStore(rootURL: root)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWorkout(_ name: String) -> RunWorkout {
        RunWorkout(
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_700_000_000)),
            source: .gpx,
            routePoints: [],
            summary: RunSummary(totalDistanceMeters: 5_000, totalElapsedSeconds: 1_500)
        )
    }

    private func entities(_ workouts: [RunWorkout]) -> [RunEntity] {
        workouts.map { RunEntity(WorkoutSummary($0)) }
    }

    // MARK: - After launch

    @Test func testAnEmptyIndexIsFilledAfterLaunch() async {
        let index = FakeRunIndex()
        let indexer = RunSpotlightIndexer(index: index)

        await indexer.sync(entities([makeWorkout("A"), makeWorkout("B")]))

        #expect(await index.writes == [.replaceAll(names: ["A", "B"])])
        #expect(await index.state != nil)
    }

    @Test func testAnIndexInStepIsNotWrittenAfterLaunch() async {
        let runs = entities([makeWorkout("A"), makeWorkout("B")])
        let index = FakeRunIndex()
        await RunSpotlightIndexer(index: index).sync(runs)

        // The next launch: a new indexer, the same library.
        await RunSpotlightIndexer(index: index).sync(runs)

        #expect(await index.writes.count == 1)
    }

    @Test func testAnIndexOutOfStepIsReplacedAfterLaunch() async {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let index = FakeRunIndex()
        await RunSpotlightIndexer(index: index).sync(entities(workouts))

        // The library changed while the index was not written.
        await RunSpotlightIndexer(index: index).sync(entities([workouts[0]]))

        #expect(await index.writes.last == .replaceAll(names: ["A"]))
        #expect(await index.runs.keys.sorted { $0.uuidString < $1.uuidString } == [workouts[0].id])
    }

    // MARK: - Library changes

    @Test func testOnlyTheChangedRunsAreWritten() async {
        var first = makeWorkout("A")
        let second = makeWorkout("B")
        let index = FakeRunIndex()
        let indexer = RunSpotlightIndexer(index: index)
        await indexer.sync(entities([first, second]))

        // Import.
        let imported = makeWorkout("C")
        await indexer.sync(entities([first, second, imported]))
        #expect(await index.writes.last == .update(indexing: ["C"], deleting: []))

        // Rename.
        first.metadata.name = "A renamed"
        await indexer.sync(entities([first, second, imported]))
        #expect(await index.writes.last == .update(indexing: ["A renamed"], deleting: []))

        // Delete.
        await indexer.sync(entities([first, imported]))
        #expect(await index.writes.last == .update(indexing: [], deleting: [second.id]))

        // No change.
        await indexer.sync(entities([first, imported]))
        #expect(await index.writes.count == 4)

        // A new tag, which Spotlight does not show.
        await indexer.sync([first, imported].map { RunEntity(WorkoutSummary($0), tagNames: ["Race"]) })
        #expect(await index.writes.count == 4)
        #expect(await Set(index.runs.values.map(\.name)) == ["A renamed", "C"])
    }

    @Test func testAFailedUpdateIsFollowedAtOnceByAFullReplace() async {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let index = FakeRunIndex()
        let indexer = RunSpotlightIndexer(index: index)
        await indexer.sync(entities(workouts))

        // B is deleted and the update for it fails.
        await index.failNextWrites(1)
        await indexer.sync(entities(Array(workouts.prefix(1))))

        #expect(await index.writes.last == .replaceAll(names: ["A"]))
        #expect(await index.runs.keys.sorted { $0.uuidString < $1.uuidString } == [workouts[0].id])
        // The indexer knows what the index holds: the same library writes nothing.
        let writeCount = await index.writes.count
        await indexer.sync(entities(Array(workouts.prefix(1))))
        #expect(await index.writes.count == writeCount)
    }

    @Test func testAFailedReplaceIsRepairedByTheNextLibrary() async {
        let workouts = [makeWorkout("A"), makeWorkout("B"), makeWorkout("C")]
        let index = FakeRunIndex()
        let indexer = RunSpotlightIndexer(index: index)
        await indexer.sync(entities(Array(workouts.prefix(1))))

        // The update and the one replace after it both fail.
        await index.failNextWrites(2)
        await indexer.sync(entities(Array(workouts.prefix(2))))
        #expect(await index.runs.count == 1)

        await indexer.sync(entities(workouts))
        #expect(await index.writes.last == .replaceAll(names: ["A", "B", "C"]))
    }

    @Test func testAnIndexChangedElsewhereIsReplaced() async {
        let workouts = [makeWorkout("A"), makeWorkout("B")]
        let index = FakeRunIndex()
        let indexer = RunSpotlightIndexer(index: index)
        await indexer.sync(entities(Array(workouts.prefix(1))))

        // The stored state no longer matches what the indexer wrote.
        await index.setState(Data([1]))
        await indexer.sync(entities(workouts))

        #expect(await index.writes.last == .replaceAll(names: ["A", "B"]))
    }

    @Test func testTheStateFollowsWhatSpotlightShows() {
        var workout = makeWorkout("A")
        let entity = RunEntity(WorkoutSummary(workout))
        workout.metadata.name = "B"
        let renamed = RunEntity(WorkoutSummary(workout))

        #expect(RunSpotlightIndexer.state(of: [entity.id: entity]) != RunSpotlightIndexer.state(of: [renamed.id: renamed]))
        #expect(RunSpotlightIndexer.state(of: [entity.id: entity]) != RunSpotlightIndexer.state(of: [:]))
        #expect(RunSpotlightIndexer.state(of: [:]).count <= 250)
    }

    /// The next launch reads the same library in any order.
    @Test func testTheStateDoesNotDependOnTheOrderOfTheRuns() {
        let runs = entities((0..<20).map { makeWorkout("Run \($0)") }).map { ($0.id, $0) }

        #expect(RunSpotlightIndexer.state(of: Dictionary(uniqueKeysWithValues: runs))
            == RunSpotlightIndexer.state(of: Dictionary(uniqueKeysWithValues: runs.reversed())))
    }

    // MARK: - What is never indexed

    @Test func testAScratchLibraryAndATestRunAreNotIndexed() {
        #expect(RunSpotlightIndexer.isEnabled(environment: [:]))
        #expect(RunSpotlightIndexer.isEnabled(environment: ["RUNPLAY_LIBRARY_ROOT": "  "]))
        #expect(!RunSpotlightIndexer.isEnabled(environment: ["RUNPLAY_LIBRARY_ROOT": "/tmp/library"]))
        #expect(!RunSpotlightIndexer.isEnabled(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
        // This process is a test run.
        #expect(!RunSpotlightIndexer.isEnabled(environment: ProcessInfo.processInfo.environment))
    }

    @Test func testDemosAndAnUnloadedLibraryAreNotIndexed() async throws {
        let demos = AppState(storeActor: nil, importService: nil, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        await demos.start()
        #expect(!demos.workouts.isEmpty)
        #expect(demos.indexableLibrary == nil)

        try store.save(WorkoutLibraryState(workoutIDs: [], selectedWorkoutID: nil), writing: [])
        let empty = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        #expect(empty.indexableLibrary == nil)
        await empty.start()
        // An empty library shows the demos; none of them is a run to index.
        let snapshot = try #require(empty.indexableLibrary)
        #expect(snapshot.runs.isEmpty)
    }

    // MARK: - With the app state

    @Test func testALibraryMovedAsideLeavesTheIndex() async throws {
        let index = FakeRunIndex()
        await RunSpotlightIndexer(index: index).sync(entities([makeWorkout("Old")]))
        let storeFolder = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: storeFolder, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: storeFolder.appendingPathComponent("Library.store"))
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        let following = RunSpotlightIndexer.keepInStep(with: appState, index: index)
        defer { following.cancel() }

        await appState.start()
        // The library can still come back.
        #expect(appState.indexableLibrary == nil)
        let folder = try #require(appState.errors.first?.oldLibraryFolder)
        appState.closeErrorAlert()
        await appState.startFreshLibrary(movingOldLibraryTo: folder)

        #expect(!appState.workouts.isEmpty)
        #expect(await index.waitForNames([]))
    }

    @Test func testTheIndexFollowsImportRenameAndDelete() async throws {
        var first = makeWorkout("A")
        let second = makeWorkout("B")
        try store.save(WorkoutLibraryState(
            workoutIDs: [first.id, second.id],
            selectedWorkoutID: nil
        ), writing: [first, second])
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            accessibilityAnnouncer: RecordingAccessibilityAnnouncer()
        )
        let index = FakeRunIndex()
        let following = RunSpotlightIndexer.keepInStep(with: appState, index: index)
        defer { following.cancel() }

        await appState.start()
        #expect(await index.waitForNames(["A", "B"]))

        appState.adoptCommittedImport(makeWorkout("C"))
        #expect(await index.waitForNames(["A", "B", "C"]))

        first.metadata.name = "A renamed"
        appState.applyEditedWorkout(first)
        #expect(await index.waitForNames(["A renamed", "B", "C"]))

        await appState.deleteWorkout(id: second.id)
        #expect(await index.waitForNames(["A renamed", "C"]))
    }
}
