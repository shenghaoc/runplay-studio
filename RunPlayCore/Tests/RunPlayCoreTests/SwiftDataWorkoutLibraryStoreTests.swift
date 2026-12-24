import Foundation
import SwiftData
import Synchronization
import Testing
@testable import RunPlayCore

@Suite final class SwiftDataWorkoutLibraryStoreTests {

    private let tempDir: URL
    private let store: SwiftDataWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkoutLibraryTests-\(UUID().uuidString)")
        store = SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeWorkout(
        id: UUID = UUID(),
        name: String = "Test Run",
        distance: Double = 5000,
        duration: Double = 1800
    ) -> RunWorkout {
        var points: [RoutePoint] = []
        for i in 0...10 {
            let point = RoutePoint(
                timestamp: Date(timeIntervalSince1970: 1_000_000 + Double(i) * 100),
                latitude: 37.0 + Double(i) * 0.0001,
                longitude: -122.0 + Double(i) * 0.0001,
                altitudeMeters: 100 + Double(i),
                distanceFromStartMeters: distance / 10 * Double(i),
                elapsedSeconds: duration / 10 * Double(i)
            )
            points.append(point)
        }
        return RunWorkout(
            id: id,
            metadata: WorkoutMetadata(name: name, startDate: Date(timeIntervalSince1970: 1_000_000)),
            source: .gpx,
            routePoints: points,
            splits: [],
            summary: RunSummary(
                totalDistanceMeters: distance,
                totalElapsedSeconds: duration
            )
        )
    }

    /// Save one run as the whole library.
    private func save(_ workout: RunWorkout) throws {
        try store.save(WorkoutLibraryState(workoutIDs: [workout.id]), writing: [workout])
    }

    /// The same library in a new container.
    private func reopened() -> SwiftDataWorkoutLibraryStore {
        SwiftDataWorkoutLibraryStore(rootURL: tempDir)
    }

    // MARK: - Library

    @Test func testNothingIsSavedYet() throws {
        #expect(try store.loadState() == nil)
        #expect(try store.loadLibrary() == nil)
    }

    /// Every kind of row, read back in a new container.
    @Test func testTheWholeLibraryPersists() throws {
        var first = makeWorkout(name: "First")
        first.metadata.notes = "Notes"
        first.metadata.startDate = Date(timeIntervalSince1970: 1_700_000_000.123)
        first.importProvenance = WorkoutImportProvenance(provider: .stravaBulkExport, providerActivityID: "1")
        first.personalRecords = WorkoutPersonalRecords(windows: [])
        let second = makeWorkout(name: "Second")
        let tags = [WorkoutTag(name: "Race", color: .red), WorkoutTag(name: "Easy", color: .green)]
        let group = WorkoutRouteGroup(name: "Loop", pinnedRepresentativeWorkoutID: first.id)
        var state = WorkoutLibraryState(
            workoutIDs: [second.id, first.id],
            selectedWorkoutID: first.id,
            favoriteWorkoutIDs: [second.id],
            tags: tags,
            tagAssignments: [
                WorkoutTagAssignment(workoutID: first.id, tagIDs: tags.map(\.id)),
                WorkoutTagAssignment(workoutID: second.id, tagIDs: [tags[1].id]),
            ],
            smartCollections: [
                WorkoutSmartCollection(
                    name: "Races",
                    query: WorkoutLibrarySavedQuery(
                        searchText: "race",
                        filter: WorkoutLibraryFilter(tags: .selected(tagIDs: [tags[0].id], match: .any))
                    )
                ),
                WorkoutSmartCollection(name: "All", query: WorkoutLibrarySavedQuery()),
            ],
            routeGroups: [group],
            routeGroupAssignments: [
                WorkoutRouteGroupAssignment(workoutID: first.id, groupID: group.id),
                WorkoutRouteGroupAssignment(workoutID: second.id, groupID: nil),
            ]
        )
        state.sortAssignmentsDeterministically()
        state.sortRouteGroupAssignmentsDeterministically()
        try store.save(state, writing: [first, second])

        let library = try #require(try reopened().loadLibrary())
        #expect(library.state == state)
        #expect(library.summaries == [second, first].map(WorkoutSummary.init))
        #expect(library.damagedRunIDs.isEmpty)
        #expect(try reopened().loadState() == state)
        #expect(try reopened().loadWorkout(id: first.id) == first, "dates keep their fractions")
        #expect(try reopened().loadWorkout(id: second.id) == second)
    }

    /// Every stored summary value of a run that has them all.
    @Test func testEverySummaryValuePersists() throws {
        var workout = makeWorkout()
        workout.metadata = WorkoutMetadata(
            name: "Name", notes: "Notes", activityType: "trail_running",
            startDate: Date(timeIntervalSince1970: 1_000_000.25), endDate: Date(timeIntervalSince1970: 1_003_600.75),
            deviceName: "Watch"
        )
        workout.metadata.recordedUTCOffsetSeconds = -12_600
        workout.summary = RunSummary(
            totalDistanceMeters: 5_001, totalElapsedSeconds: 2_000, totalActiveSeconds: 1_900, totalMovingSeconds: 1_700,
            movingPaceSecondsPerKilometer: 1.5, movingAverageSpeedMetersPerSecond: 2.5,
            averagePaceSecondsPerKilometer: 3.5, elapsedPaceSecondsPerKilometer: 4.5,
            averageSpeedMetersPerSecond: 5.5, elapsedAverageSpeedMetersPerSecond: 6.5,
            elevationGainMeters: 7.5, elevationLossMeters: 8.5, averageHeartRateBPM: 9.5, maxHeartRateBPM: 10.5,
            caloriesEstimate: 11.5, averagePowerWatts: 12.5, maxPowerWatts: 13.5, best20MinutePowerWatts: 14.5,
            averageGroundContactTimeMilliseconds: 15.5, averageVerticalOscillationMillimeters: 16.5,
            averageVerticalRatioPercent: 17.5, averageStanceTimeBalancePercent: 18.5, averageStepLengthMeters: 19.5,
            rawElevationGainMeters: 20.5, rawElevationLossMeters: 21.5, distanceProvenance: .sourceReported
        )
        try save(workout)

        let library = try #require(try reopened().loadLibrary())
        #expect(library.summaries == [WorkoutSummary(workout)])
    }

    /// Data that a batch import has staged is not part of the library yet.
    @Test func testDataOfAnUnlistedRunCannotBeOpened() throws {
        let staged = makeWorkout(name: "Staged")
        try store.savePayloads([.init(staged)])
        #expect(store.hasData(for: staged.id))
        #expect(throws: WorkoutLibraryError.workoutMissing(staged.id)) {
            _ = try store.loadWorkout(id: staged.id)
        }
        try save(staged)
        #expect(try store.loadWorkout(id: staged.id) == staged)
    }

    @Test func testDamagedSummaryDetailIsLeftOutAndReported() throws {
        var workout = makeWorkout()
        workout.personalRecords = WorkoutPersonalRecords(windows: [])
        try save(workout)
        let context = try store.makeContext()
        try #require(try context.fetch(FetchDescriptor<RunRecord>()).first).personalRecords = Data("{".utf8)
        try context.save()

        let library = try #require(try reopened().loadLibrary())
        #expect(library.damagedRunIDs == [workout.id])
        #expect(library.summaries.first?.metadata == workout.metadata)
        #expect(library.summaries.first?.personalRecords == nil)
        #expect(try reopened().loadWorkout(id: workout.id) == workout)
    }

    // MARK: - Partial writes

    /// Rows read with only some of their values must keep the others.
    @Test func testReorderAndFavoriteKeepTheOtherValues() throws {
        let workouts = (0..<4).map { makeWorkout(name: "Run \($0)", distance: Double($0 + 1) * 1_000) }
        var state = WorkoutLibraryState(workoutIDs: workouts.map(\.id))
        try store.save(state, writing: workouts)

        state.workoutIDs.reverse()
        state.favoriteWorkoutIDs = [workouts[2].id]
        try store.save(state)
        try store.saveFavorite(true, workoutID: workouts[0].id)
        try store.saveSelection(workouts[1].id)

        let library = try #require(try reopened().loadLibrary())
        #expect(library.summaries == workouts.reversed().map(WorkoutSummary.init))
        #expect(library.state.favoriteWorkoutIDs == [workouts[0].id, workouts[2].id])
        #expect(library.state.selectedWorkoutID == workouts[1].id)
        for workout in workouts {
            #expect(try reopened().loadWorkout(id: workout.id) == workout)
        }
    }

    @Test func testANewlyListedRunNeedsItsData() throws {
        let workout = makeWorkout()
        try save(workout)
        let before = try store.savedState()
        var state = before
        let missing = UUID()
        state.workoutIDs.append(missing)

        #expect(throws: WorkoutLibraryError.workoutMissing(missing)) { try store.save(state) }
        #expect(throws: WorkoutLibraryError.workoutMissing(missing)) {
            try store.save(state, summaries: [WorkoutSummary(RunWorkout(id: missing))], payloads: [])
        }
        #expect(throws: WorkoutLibraryError.workoutMissing(missing)) {
            try store.saveWorkout(RunWorkout(id: missing))
        }
        #expect(try reopened().savedState() == before)
        #expect(try reopened().payloadCount() == 1)
    }

    /// A run's row and its data are written together or not at all.
    @Test func testFailedSaveLeavesTheOldRun() throws {
        let workout = makeWorkout(name: "Original")
        try save(workout)
        let failing = SwiftDataWorkoutLibraryStore(rootURL: tempDir) {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        var updated = workout
        updated.metadata.name = "Updated"

        let error = #expect(throws: WorkoutLibraryError.self) { try failing.saveWorkout(updated) }
        guard let error, case .writeFailed = error else {
            Issue.record("Expected writeFailed, got \(String(describing: error))"); return
        }
        #expect(throws: WorkoutLibraryError.self) { try failing.save(WorkoutLibraryState()) }

        #expect(try reopened().loadLibrary()?.summaries == [WorkoutSummary(workout)])
        #expect(try reopened().loadWorkout(id: workout.id) == workout)
    }

    /// Core Data traps when a fetch meets a save that replaces the same
    /// external file, so the store keeps the two apart.
    @Test func testARunCanBeReadWhileItIsRewritten() async throws {
        let id = UUID()
        func version(_ number: Int) -> RunWorkout {
            var workout = RunWorkout(id: id, routePoints: [])
            // Large enough to be stored outside the database file.
            workout.metadata.notes = "\(number) " + String(repeating: "x", count: 1_000_000)
            return workout
        }
        try save(version(0))
        let rewriting = Mutex(true)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { [store] in
                    while rewriting.withLock({ $0 }) {
                        _ = try store.loadWorkout(id: id)
                    }
                }
            }
            defer { rewriting.withLock { $0 = false } }
            for number in 1...100 {
                let workout = version(number)
                try store.saveWorkout(workout)
                #expect(try store.loadWorkout(id: id) == workout)
            }
        }
        #expect(externalFiles().count == 1, "the replaced files are deleted")
    }

    // MARK: - Deleting

    /// Files of `.externalStorage` values, which SwiftData keeps beside the
    /// store. The folder is found, not named, because its name is not ours.
    private func externalFiles() -> [String] {
        let all = FileManager.default.subpaths(atPath: tempDir.path) ?? []
        return all.filter { path in
            var isDirectory: ObjCBool = false
            let url = tempDir.appendingPathComponent(path)
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            return !isDirectory.boolValue && path.contains("/")
        }
    }

    @Test func testDeletingARunRemovesEveryRowOfIt() async throws {
        var workout = makeWorkout(name: "Deleted")
        // Large enough to be stored outside the database file.
        workout.metadata.notes = String(repeating: "x", count: 1_000_000)
        let kept = makeWorkout(name: "Kept")
        let tag = WorkoutTag(name: "Race")
        let group = WorkoutRouteGroup(name: "Loop")
        try store.save(
            WorkoutLibraryState(
                workoutIDs: [workout.id, kept.id],
                selectedWorkoutID: workout.id,
                favoriteWorkoutIDs: [workout.id],
                tags: [tag],
                tagAssignments: [WorkoutTagAssignment(workoutID: workout.id, tagIDs: [tag.id])],
                routeGroups: [group],
                routeGroupAssignments: [WorkoutRouteGroupAssignment(workoutID: workout.id, groupID: group.id)]
            ),
            writing: [workout, kept]
        )
        #expect(externalFiles().count == 1)

        let actor = WorkoutLibraryStoreActor(store: store)
        #expect(try await actor.deleteWorkout(id: workout.id, newSelectedID: kept.id) == .deletedSelected)

        let context = try reopened().makeContext()
        #expect(try context.fetch(FetchDescriptor<RunRecord>()).map(\.workoutID) == [kept.id])
        #expect(try context.fetch(FetchDescriptor<RunPayload>()).map(\.workoutID) == [kept.id])
        #expect(try context.fetchCount(FetchDescriptor<TagAssignmentRecord>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<RouteGroupAssignmentRecord>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<RouteGroupRecord>()) == 0, "the group lost its last run")
        #expect(try context.fetchCount(FetchDescriptor<TagRecord>()) == 1)
        #expect(externalFiles().isEmpty)
        #expect(throws: WorkoutLibraryError.workoutMissing(workout.id)) {
            _ = try store.loadWorkout(id: workout.id)
        }
    }

    // MARK: - Run data

    @Test func testRecordedLapsAndDiagnosticsSurviveReload() throws {
        var workout = makeWorkout(name: "Recorded Lap Persistence")
        workout.source = .fit
        let lapID = UUID()
        workout.recordedLaps = [RecordedLap(
            id: lapID,
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            startElapsedSeconds: 0,
            endElapsedSeconds: 360,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            elapsedSeconds: 360,
            activeSeconds: 350,
            movingSeconds: 340,
            reportedMetrics: RecordedLapReportedMetrics(
                elapsedSeconds: 361,
                distanceMeters: 1_005,
                rawTriggerValue: "0"
            )
        )]
        workout.recordedLapDiagnostics = RecordedLapDiagnostics(
            sourceLapCount: 1,
            importedLapCount: 1,
            triggersAvailable: true
        )

        try save(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.recordedLaps.count == 1)
        #expect(loaded.recordedLaps[0].id == lapID)
        #expect(loaded.recordedLaps[0].trigger == .manual)
        #expect(loaded.recordedLaps[0].reportedMetrics?.distanceMeters == 1_005)
        #expect(loaded.recordedLapDiagnostics == workout.recordedLapDiagnostics)
    }

    @Test func testMalformedStoredLapIsSkippedWithoutLosingValidWorkout() throws {
        var workout = makeWorkout(name: "Partially Corrupt Laps")
        workout.recordedLaps = [RecordedLap(
            lapIndex: 1,
            source: .fit,
            trigger: .manual,
            startElapsedSeconds: 0,
            endElapsedSeconds: 360,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            elapsedSeconds: 360,
            activeSeconds: 360,
            movingSeconds: 360
        )]
        workout.recordedLapDiagnostics = RecordedLapDiagnostics(
            sourceLapCount: 1,
            importedLapCount: 1,
            triggersAvailable: true
        )
        try save(workout)
        try store.editJSON(of: workout.id) { json in
            var laps = try #require(json["recordedLaps"] as? [[String: Any]])
            laps.append(["lapIndex": "not-an-integer"])
            json["recordedLaps"] = laps
        }

        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.routePoints.count == workout.routePoints.count)
        #expect(loaded.recordedLaps.count == 1)
        #expect(loaded.recordedLapDiagnostics.sourceLapCount == 2)
        #expect(loaded.recordedLapDiagnostics.importedLapCount == 1)
        #expect(loaded.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(loaded.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }


    @Test func testUnreadableRunDataIsReportedCorrupted() throws {
        let valid = makeWorkout(name: "Valid")
        let garbage = makeWorkout()
        let incomplete = makeWorkout()
        try store.save(
            WorkoutLibraryState(workoutIDs: [valid.id, garbage.id, incomplete.id]),
            writing: [valid, garbage, incomplete]
        )
        try store.damageData(of: garbage.id)
        try store.editJSON(of: incomplete.id) { json in
            var summary = try #require(json["summary"] as? [String: Any])
            summary.removeValue(forKey: "totalDistanceMeters")
            json["summary"] = summary
        }

        #expect(try reopened().loadWorkout(id: valid.id) == valid)
        for id in [garbage.id, incomplete.id] {
            let error = #expect(throws: WorkoutLibraryError.self) { _ = try reopened().loadWorkout(id: id) }
            guard let error, case .workoutCorrupted(id, _) = error else {
                Issue.record("Expected workoutCorrupted, got \(String(describing: error))"); continue
            }
        }
    }

    // MARK: - Route Points Round-Trip

    @Test func testRoutePointsRoundTrip() throws {
        let point = RoutePoint(
            timestamp: Date(timeIntervalSince1970: 1_000_000),
            latitude: 37.7749,
            longitude: -122.4194,
            altitudeMeters: 10.5,
            distanceFromStartMeters: 100,
            elapsedSeconds: 60,
            speedMetersPerSecond: 3.2,
            paceSecondsPerKilometer: 312.5,
            heartRateBPM: 155,
            cadence: 180
        )
        let workout = RunWorkout(
            id: UUID(),
            metadata: WorkoutMetadata(),
            source: .gpx,
            routePoints: [point],
            splits: [],
            summary: RunSummary()
        )

        try save(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        let lp = loaded.routePoints.first!
        #expect(lp.latitude == 37.7749)
        #expect(lp.longitude == -122.4194)
        #expect(lp.altitudeMeters == 10.5)
        #expect(lp.heartRateBPM == 155)
        #expect(lp.cadence == 180)
    }

    // MARK: - Summary Round-Trip

    @Test func testSummaryRoundTrip() throws {
        var workout = makeWorkout()
        workout.summary = RunSummary(
            totalDistanceMeters: 10000,
            totalElapsedSeconds: 3600,
            averagePaceSecondsPerKilometer: 360,
            averageSpeedMetersPerSecond: 2.78,
            elevationGainMeters: 150,
            elevationLossMeters: 120,
            averageHeartRateBPM: 160,
            maxHeartRateBPM: 185
        )

        try save(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.summary.totalDistanceMeters == 10000)
        #expect(loaded.summary.totalElapsedSeconds == 3600)
        #expect(loaded.summary.averagePaceSecondsPerKilometer == 360)
        #expect(loaded.summary.elevationGainMeters == 150)
        #expect(loaded.summary.averageHeartRateBPM == 160)
        #expect(loaded.summary.maxHeartRateBPM == 185)
    }

    // MARK: - Splits Round-Trip

    @Test func testSplitsRoundTrip() throws {
        let split = RunSplit(
            splitIndex: 0,
            distanceMeters: 1000,
            elapsedSeconds: 300,
            paceSecondsPerKilometer: 300,
            averageHeartRateBPM: 155,
            elevationGainMeters: 10,
            startDistanceMeters: 0,
            endDistanceMeters: 1000
        )
        var workout = makeWorkout()
        workout.splits = [split]

        try save(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.splits.count == 1)
        #expect(loaded.splits[0].splitIndex == 0)
        #expect(loaded.splits[0].paceSecondsPerKilometer == 300)
        #expect(loaded.splits[0].averageHeartRateBPM == 155)
    }

    // MARK: - Segments Round-Trip

    @Test func testSegmentsRoundTrip() throws {
        let segment = SegmentHighlight(
            type: .fastest1km,
            title: "Fastest Kilometer",
            subtitle: "4:30 /km",
            startDistanceMeters: 1000,
            endDistanceMeters: 2000,
            startElapsedSeconds: 300,
            endElapsedSeconds: 570,
            durationSeconds: 270,
            distanceMeters: 1000,
            paceSecondsPerKilometer: 270,
            sourcePointRange: 10..<20
        )
        var workout = makeWorkout()
        workout.segments = [segment]

        try save(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.segments.count == 1)
        #expect(loaded.segments[0].type == .fastest1km)
        #expect(loaded.segments[0].title == "Fastest Kilometer")
        #expect(loaded.segments[0].paceSecondsPerKilometer == 270)
    }

}
