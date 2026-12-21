import Foundation
import RunPlayCore
import Testing
@testable import RunPlayStudio

@Suite struct RecentWorkoutCacheTests {
    private let ids = (0..<10).map { _ in UUID() }

    @Test func testOldestEntryGoesFirst() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<4 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        #expect(!cache.contains(ids[0]))
        #expect(cache.value(for: ids[3]) == 3)
    }

    @Test func testUseKeepsAnEntry() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        #expect(cache.value(for: ids[0]) == 0)
        cache.insert(3, for: ids[3], pointCount: 1)
        #expect(cache.contains(ids[0]))
        #expect(!cache.contains(ids[1]))
    }

    @Test func testPointCountIsBounded() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 100)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 40)
        }
        #expect(!cache.contains(ids[0]))
        #expect(cache.contains(ids[1]))
        #expect(cache.contains(ids[2]))
    }

    /// The entry just inserted stays, however long its route.
    @Test func testTheInsertedEntryStays() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 100)
        cache.insert(0, for: ids[0], pointCount: 1_000)
        #expect(cache.contains(ids[0]))
        cache.insert(1, for: ids[1], pointCount: 1_000)
        #expect(!cache.contains(ids[0]))
        #expect(cache.contains(ids[1]))
    }

    /// The displayed workouts stay, however long ago they were used. Open A,
    /// compare with B, then open C and D: B is still the comparison.
    @Test func testDisplayedEntriesStayWhateverTheirAge() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 200_000)
        cache.insert(0, for: ids[0], pointCount: 80_000)
        cache.insert(1, for: ids[1], pointCount: 80_000, displayed: [ids[0]])
        cache.insert(2, for: ids[2], pointCount: 80_000, displayed: [ids[0], ids[1]])
        #expect(cache.contains(ids[0]))
        #expect(cache.contains(ids[1]))
        cache.insert(3, for: ids[3], pointCount: 80_000, displayed: [ids[2], ids[1]])
        #expect(!cache.contains(ids[0]))
        #expect(cache.contains(ids[1]), "the comparison stays")
        #expect(cache.contains(ids[2]))
        #expect(cache.contains(ids[3]))
    }

    /// A peek leaves the order in which entries leave as it is.
    @Test func testPeekDoesNotCountAsAUse() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        #expect(cache.peek(for: ids[0]) == 0)
        cache.insert(3, for: ids[3], pointCount: 1)
        #expect(!cache.contains(ids[0]))
        #expect(cache.contains(ids[1]))
    }

    @Test func testInsertReplacesAndRemoveForgets() {
        var cache = RecentWorkoutCache<Int>()
        cache.insert(1, for: ids[0], pointCount: 1)
        cache.insert(2, for: ids[0], pointCount: 1)
        #expect(cache.value(for: ids[0]) == 2)
        cache.remove(ids[0])
        #expect(cache.value(for: ids[0]) == nil)
    }
}

@MainActor
@Suite struct WorkoutDetailLoaderCacheTests {
    private func makeWorkout(points: Int = 3) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Run", startDate: start),
            source: .gpx,
            routePoints: (0..<points).map { (index: Int) -> RoutePoint in
                RoutePoint(
                    timestamp: start.addingTimeInterval(Double(index)),
                    latitude: 37,
                    longitude: -122 + Double(index) * 0.0001,
                    elapsedSeconds: Double(index)
                )
            },
            summary: RunSummary(totalDistanceMeters: 10, totalElapsedSeconds: Double(points))
        )
    }

    @Test func testAnOpenedRunIsNotReadAgain() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workout(id: workout.id)
        #expect(loader.workoutInMemory(id: workout.id) == workout)
        _ = try await loader.workout(id: workout.id)
        #expect(source.readCount == 1)
    }

    @Test func testOneUseReadsKeepNothing() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workoutForOneUse(id: workout.id)
        #expect(loader.workoutInMemory(id: workout.id) == nil)
    }

    @Test func testRecentRunsAreBounded() async throws {
        let workouts = (0..<8).map { _ in makeWorkout() }
        let loader = WorkoutDetailLoader(store: CountingWorkoutSource(workouts))
        for workout in workouts {
            _ = try await loader.workout(id: workout.id)
        }
        #expect(loader.workoutInMemory(id: workouts[0].id) == nil)
        #expect(loader.workoutInMemory(id: workouts[7].id) != nil)
    }

    @Test func testAChangedRunReplacesItsKeptCopy() async throws {
        let workout = makeWorkout()
        let loader = WorkoutDetailLoader(store: CountingWorkoutSource([workout]))
        _ = try await loader.workout(id: workout.id)
        var renamed = workout
        renamed.metadata.name = "Renamed"
        loader.workoutDidChange(renamed)
        #expect(loader.workoutInMemory(id: workout.id)?.metadata.name == "Renamed")
        loader.forget(workout.id)
        #expect(loader.workoutInMemory(id: workout.id) == nil)
    }

    /// A one-use read of a kept run does not make it the run used last.
    @Test func testOneUseReadsDoNotChangeWhichRunsStay() async throws {
        let workouts = (0..<7).map { _ in makeWorkout() }
        let source = CountingWorkoutSource(workouts)
        let loader = WorkoutDetailLoader(store: source)
        for workout in workouts.prefix(6) {
            _ = try await loader.workout(id: workout.id)
        }
        _ = try await loader.workoutForOneUse(id: workouts[0].id)
        #expect(source.readCount == 6, "a kept run is not read again")
        _ = try await loader.workout(id: workouts[6].id)
        #expect(loader.workoutInMemory(id: workouts[0].id) == nil)
        #expect(loader.workoutInMemory(id: workouts[1].id) != nil)
    }

    /// The displayed runs stay while six others are opened.
    @Test func testDisplayedRunsAreNotReadAgain() async throws {
        let workouts = (0..<9).map { _ in makeWorkout() }
        let source = CountingWorkoutSource(workouts)
        let loader = WorkoutDetailLoader(store: source)
        loader.displayedWorkoutIDs = { [workouts[0].id, workouts[1].id] }
        for workout in workouts {
            _ = try await loader.workout(id: workout.id)
        }
        #expect(source.readCount == 9)
        _ = try await loader.workout(id: workouts[0].id)
        _ = try await loader.workout(id: workouts[1].id)
        #expect(source.readCount == 9)
        #expect(loader.workoutInMemory(id: workouts[2].id) == nil)
    }

    /// A value whose save failed is not a saved snapshot: it replaces the
    /// kept copy of the file, and a saved change makes the file current again.
    @Test func testAnUnsavedChangeIsKeptApartFromSavedSnapshots() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workout(id: workout.id)
        var corrected = workout
        corrected.metadata.name = "Corrected"

        loader.workoutDidChange(corrected, isSaved: false)
        #expect(loader.hasUnwrittenChanges(id: workout.id))
        #expect(loader.workoutInMemory(id: workout.id)?.metadata.name == "Corrected")

        // The retry saved it. The next opening reads the file.
        loader.workoutDidChange(corrected, isSaved: true)
        #expect(!loader.hasUnwrittenChanges(id: workout.id))
        #expect(loader.workoutInMemory(id: workout.id) == nil)
        _ = try await loader.workout(id: workout.id)
        #expect(source.readCount == 2)
    }

    /// A run deleted while it is read is not kept, and its reader gets no
    /// workout.
    @Test func testAReadOvertakenByADeletionIsNotKept() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        source.duringRead = { [weak loader, weak source] in
            source?.remove(workout.id)
            loader?.forget(workout.id)
        }
        do {
            _ = try await loader.workout(id: workout.id)
            Issue.record("the deleted run must not open")
        } catch {}
        #expect(loader.workoutInMemory(id: workout.id) == nil)
    }

    /// A read that began before the library was replaced gives its caller the
    /// workout, but is not kept.
    @Test func testAReadOvertakenByALibraryReplacementIsNotKept() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        source.duringRead = { [weak loader] in loader?.forgetAll() }
        _ = try await loader.workout(id: workout.id)
        #expect(loader.workoutInMemory(id: workout.id) == nil)
    }

    /// Analysis contexts are as large as the route, so only recent ones stay.
    @Test func testAnalysisContextsAreBounded() {
        let cache = WorkoutAnalysisContextCache()
        let workouts = (0..<8).map { _ in makeWorkout(points: 10) }
        let first = cache.context(for: workouts[0])
        for workout in workouts.dropFirst() {
            _ = cache.context(for: workout)
        }
        #expect(cache.cachedContext(for: workouts[0]) == nil)
        #expect(cache.cachedContext(for: workouts[7]) != nil)
        _ = first
    }
}

@MainActor
private final class CountingWorkoutSource: WorkoutLoading {
    private var workouts: [UUID: RunWorkout]
    private(set) var readCount = 0
    /// Runs once, while the first read is under way.
    var duringRead: (() -> Void)?

    func remove(_ id: UUID) {
        workouts[id] = nil
    }

    init(_ workouts: [RunWorkout]) {
        self.workouts = Dictionary(uniqueKeysWithValues: workouts.map { ($0.id, $0) })
    }

    func loadWorkout(id: UUID) async throws -> RunWorkout {
        readCount += 1
        guard let workout = workouts[id] else { throw WorkoutLibraryError.workoutFileMissing(id) }
        if let duringRead {
            self.duringRead = nil
            duringRead()
        }
        return workout
    }

    func loadWorkouts(ids: [UUID]) async throws -> [RunWorkout] {
        try ids.map { id in
            guard let workout = workouts[id] else { throw WorkoutLibraryError.workoutFileMissing(id) }
            return workout
        }
    }
}
