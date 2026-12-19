import Foundation
import RunPlayCore
import XCTest
@testable import RunPlayStudio

final class RecentWorkoutCacheTests: XCTestCase {
    private let ids = (0..<10).map { _ in UUID() }

    func testOldestEntryGoesFirst() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<4 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        XCTAssertFalse(cache.contains(ids[0]))
        XCTAssertEqual(cache.value(for: ids[3]), 3)
    }

    func testUseKeepsAnEntry() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        XCTAssertEqual(cache.value(for: ids[0]), 0)
        cache.insert(3, for: ids[3], pointCount: 1)
        XCTAssertTrue(cache.contains(ids[0]))
        XCTAssertFalse(cache.contains(ids[1]))
    }

    func testPointCountIsBounded() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 100)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 40)
        }
        XCTAssertFalse(cache.contains(ids[0]))
        XCTAssertTrue(cache.contains(ids[1]))
        XCTAssertTrue(cache.contains(ids[2]))
    }

    /// The entry just inserted stays, however long its route.
    func testTheInsertedEntryStays() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 100)
        cache.insert(0, for: ids[0], pointCount: 1_000)
        XCTAssertTrue(cache.contains(ids[0]))
        cache.insert(1, for: ids[1], pointCount: 1_000)
        XCTAssertFalse(cache.contains(ids[0]))
        XCTAssertTrue(cache.contains(ids[1]))
    }

    /// The displayed workouts stay, however long ago they were used. Open A,
    /// compare with B, then open C and D: B is still the comparison.
    func testDisplayedEntriesStayWhateverTheirAge() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 10, maximumPointCount: 200_000)
        cache.insert(0, for: ids[0], pointCount: 80_000)
        cache.insert(1, for: ids[1], pointCount: 80_000, displayed: [ids[0]])
        cache.insert(2, for: ids[2], pointCount: 80_000, displayed: [ids[0], ids[1]])
        XCTAssertTrue(cache.contains(ids[0]))
        XCTAssertTrue(cache.contains(ids[1]))
        cache.insert(3, for: ids[3], pointCount: 80_000, displayed: [ids[2], ids[1]])
        XCTAssertFalse(cache.contains(ids[0]))
        XCTAssertTrue(cache.contains(ids[1]), "the comparison stays")
        XCTAssertTrue(cache.contains(ids[2]))
        XCTAssertTrue(cache.contains(ids[3]))
    }

    /// A peek leaves the order in which entries leave as it is.
    func testPeekDoesNotCountAsAUse() {
        var cache = RecentWorkoutCache<Int>(maximumCount: 3, maximumPointCount: 1_000)
        for index in 0..<3 {
            cache.insert(index, for: ids[index], pointCount: 1)
        }
        XCTAssertEqual(cache.peek(for: ids[0]), 0)
        cache.insert(3, for: ids[3], pointCount: 1)
        XCTAssertFalse(cache.contains(ids[0]))
        XCTAssertTrue(cache.contains(ids[1]))
    }

    func testInsertReplacesAndRemoveForgets() {
        var cache = RecentWorkoutCache<Int>()
        cache.insert(1, for: ids[0], pointCount: 1)
        cache.insert(2, for: ids[0], pointCount: 1)
        XCTAssertEqual(cache.value(for: ids[0]), 2)
        cache.remove(ids[0])
        XCTAssertNil(cache.value(for: ids[0]))
    }
}

@MainActor
final class WorkoutDetailLoaderCacheTests: XCTestCase {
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

    func testAnOpenedRunIsNotReadAgain() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workout(id: workout.id)
        XCTAssertEqual(loader.workoutInMemory(id: workout.id), workout)
        _ = try await loader.workout(id: workout.id)
        XCTAssertEqual(source.readCount, 1)
    }

    func testOneUseReadsKeepNothing() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workoutForOneUse(id: workout.id)
        XCTAssertNil(loader.workoutInMemory(id: workout.id))
    }

    func testRecentRunsAreBounded() async throws {
        let workouts = (0..<8).map { _ in makeWorkout() }
        let loader = WorkoutDetailLoader(store: CountingWorkoutSource(workouts))
        for workout in workouts {
            _ = try await loader.workout(id: workout.id)
        }
        XCTAssertNil(loader.workoutInMemory(id: workouts[0].id))
        XCTAssertNotNil(loader.workoutInMemory(id: workouts[7].id))
    }

    func testAChangedRunReplacesItsKeptCopy() async throws {
        let workout = makeWorkout()
        let loader = WorkoutDetailLoader(store: CountingWorkoutSource([workout]))
        _ = try await loader.workout(id: workout.id)
        var renamed = workout
        renamed.metadata.name = "Renamed"
        loader.workoutDidChange(renamed)
        XCTAssertEqual(loader.workoutInMemory(id: workout.id)?.metadata.name, "Renamed")
        loader.forget(workout.id)
        XCTAssertNil(loader.workoutInMemory(id: workout.id))
    }

    /// A one-use read of a kept run does not make it the run used last.
    func testOneUseReadsDoNotChangeWhichRunsStay() async throws {
        let workouts = (0..<7).map { _ in makeWorkout() }
        let source = CountingWorkoutSource(workouts)
        let loader = WorkoutDetailLoader(store: source)
        for workout in workouts.prefix(6) {
            _ = try await loader.workout(id: workout.id)
        }
        _ = try await loader.workoutForOneUse(id: workouts[0].id)
        XCTAssertEqual(source.readCount, 6, "a kept run is not read again")
        _ = try await loader.workout(id: workouts[6].id)
        XCTAssertNil(loader.workoutInMemory(id: workouts[0].id))
        XCTAssertNotNil(loader.workoutInMemory(id: workouts[1].id))
    }

    /// The displayed runs stay while six others are opened.
    func testDisplayedRunsAreNotReadAgain() async throws {
        let workouts = (0..<9).map { _ in makeWorkout() }
        let source = CountingWorkoutSource(workouts)
        let loader = WorkoutDetailLoader(store: source)
        loader.displayedWorkoutIDs = { [workouts[0].id, workouts[1].id] }
        for workout in workouts {
            _ = try await loader.workout(id: workout.id)
        }
        XCTAssertEqual(source.readCount, 9)
        _ = try await loader.workout(id: workouts[0].id)
        _ = try await loader.workout(id: workouts[1].id)
        XCTAssertEqual(source.readCount, 9)
        XCTAssertNil(loader.workoutInMemory(id: workouts[2].id))
    }

    /// A value whose save failed is not a saved snapshot: it replaces the
    /// kept copy of the file, and a saved change makes the file current again.
    func testAnUnsavedChangeIsKeptApartFromSavedSnapshots() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        _ = try await loader.workout(id: workout.id)
        var corrected = workout
        corrected.metadata.name = "Corrected"

        loader.workoutDidChange(corrected, isSaved: false)
        XCTAssertTrue(loader.hasUnwrittenChanges(id: workout.id))
        XCTAssertEqual(loader.workoutInMemory(id: workout.id)?.metadata.name, "Corrected")

        // The retry saved it. The next opening reads the file.
        loader.workoutDidChange(corrected, isSaved: true)
        XCTAssertFalse(loader.hasUnwrittenChanges(id: workout.id))
        XCTAssertNil(loader.workoutInMemory(id: workout.id))
        _ = try await loader.workout(id: workout.id)
        XCTAssertEqual(source.readCount, 2)
    }

    /// A run deleted while it is read is not kept, and its reader gets no
    /// workout.
    func testAReadOvertakenByADeletionIsNotKept() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        source.duringRead = { [weak loader, weak source] in
            source?.remove(workout.id)
            loader?.forget(workout.id)
        }
        do {
            _ = try await loader.workout(id: workout.id)
            XCTFail("the deleted run must not open")
        } catch {}
        XCTAssertNil(loader.workoutInMemory(id: workout.id))
    }

    /// A read that began before the library was replaced gives its caller the
    /// workout, but is not kept.
    func testAReadOvertakenByALibraryReplacementIsNotKept() async throws {
        let workout = makeWorkout()
        let source = CountingWorkoutSource([workout])
        let loader = WorkoutDetailLoader(store: source)
        source.duringRead = { [weak loader] in loader?.forgetAll() }
        _ = try await loader.workout(id: workout.id)
        XCTAssertNil(loader.workoutInMemory(id: workout.id))
    }

    /// Analysis contexts are as large as the route, so only recent ones stay.
    func testAnalysisContextsAreBounded() {
        let cache = WorkoutAnalysisContextCache()
        let workouts = (0..<8).map { _ in makeWorkout(points: 10) }
        let first = cache.context(for: workouts[0])
        for workout in workouts.dropFirst() {
            _ = cache.context(for: workout)
        }
        XCTAssertNil(cache.cachedContext(for: workouts[0]))
        XCTAssertNotNil(cache.cachedContext(for: workouts[7]))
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
