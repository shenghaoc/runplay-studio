import Darwin
import Foundation
import Testing

@testable import RunPlayCore

@Suite final class FileWorkoutLibraryStoreTests {

    private let tempDir: URL
    private let store: FileWorkoutLibraryStore

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkoutLibraryTests-\(UUID().uuidString)")
        store = FileWorkoutLibraryStore(rootURL: tempDir)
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

    // MARK: - Empty Library

    @Test func testLoadManifestFromEmptyLibraryThrows() {
        let error = #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
        if let error {
            if case WorkoutLibraryError.manifestMissing = error {} else {
                Issue.record("Expected manifestMissing, got \(error)")
            }
        }
    }

    // MARK: - Save and Reload One Workout

    @Test func testSaveAndReloadOneWorkout() throws {
        let workout = makeWorkout()
        let manifest = WorkoutLibraryManifest(workoutIDs: [workout.id])

        try store.saveWorkout(workout)
        try store.saveManifest(manifest)

        let loadedManifest = try store.loadManifest()
        #expect(loadedManifest.workoutIDs == [workout.id])

        let loadedWorkout = try store.loadWorkout(id: workout.id)
        #expect(loadedWorkout.id == workout.id)
        #expect(loadedWorkout.metadata.name == "Test Run")
        #expect(loadedWorkout.summary.totalDistanceMeters == 5000)
        #expect(loadedWorkout.summary.totalElapsedSeconds == 1800)
        #expect(loadedWorkout.routePoints.count == 11)
    }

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

        try store.saveWorkout(workout)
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
        try store.saveWorkout(workout)

        let workoutURL = tempDir
            .appendingPathComponent("workouts", isDirectory: true)
            .appendingPathComponent("\(workout.id.uuidString).json")
        var json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: workoutURL)) as? [String: Any]
        )
        var laps = try #require(json["recordedLaps"] as? [[String: Any]])
        laps.append(["lapIndex": "not-an-integer"])
        json["recordedLaps"] = laps
        try JSONSerialization.data(withJSONObject: json).write(to: workoutURL, options: .atomic)

        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.routePoints.count == workout.routePoints.count)
        #expect(loaded.recordedLaps.count == 1)
        #expect(loaded.recordedLapDiagnostics.sourceLapCount == 2)
        #expect(loaded.recordedLapDiagnostics.importedLapCount == 1)
        #expect(loaded.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(loaded.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }


    // MARK: - Order Preservation

    @Test func testOrderPreservedAcrossReload() throws {
        let ids = (0..<5).map { _ in UUID() }
        let manifest = WorkoutLibraryManifest(workoutIDs: ids)
        try store.saveManifest(manifest)

        let loaded = try store.loadManifest()
        #expect(loaded.workoutIDs == ids)
    }

    // MARK: - Selected Workout Restoration

    @Test func testNilSelectedWorkoutPreserved() throws {
        let manifest = WorkoutLibraryManifest(workoutIDs: [UUID()])
        try store.saveManifest(manifest)

        let loaded = try store.loadManifest()
        #expect(loaded.selectedWorkoutID == nil)
    }

    // MARK: - Update Existing Workout

    @Test func testUpdateExistingWorkout() throws {
        let id = UUID()
        var workout = makeWorkout(id: id, name: "Original")
        try store.saveWorkout(workout)

        workout.metadata.name = "Updated"
        try store.saveWorkout(workout)

        let loaded = try store.loadWorkout(id: id)
        #expect(loaded.metadata.name == "Updated")
    }

    // MARK: - Delete Workout

    @Test func testDeleteWorkout() throws {
        let workout = makeWorkout()
        try store.saveWorkout(workout)
        #expect(store.workoutExists(id: workout.id))

        try store.deleteWorkout(id: workout.id)
        #expect(!store.workoutExists(id: workout.id))

        let error = #expect(throws: (any Error).self) {
            try store.loadWorkout(id: workout.id)
        }
        if let error {
            if case WorkoutLibraryError.workoutFileMissing = error {} else {
                Issue.record("Expected workoutFileMissing, got \(error)")
            }
        }
    }

    @Test func testDeleteNonexistentWorkoutDoesNotThrow() throws {
        // Deleting an already-missing workout is a no-op.
        try store.deleteWorkout(id: UUID())
    }

    // MARK: - Corrupt Workout File Among Valid Files

    @Test func testCorruptWorkoutFileAmongValid() throws {
        let validID = UUID()
        let corruptID = UUID()

        try store.saveWorkout(makeWorkout(id: validID, name: "Valid"))

        // Write corrupt data directly
        let corruptURL = tempDir
            .appendingPathComponent("workouts")
            .appendingPathComponent("\(corruptID.uuidString).json")
        try FileManager.default.createDirectory(
            at: corruptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "not valid json".data(using: .utf8)!.write(to: corruptURL)

        // Valid workout loads fine
        let valid = try store.loadWorkout(id: validID)
        #expect(valid.metadata.name == "Valid")

        // Corrupt workout throws
        let error = #expect(throws: (any Error).self) {
            try store.loadWorkout(id: corruptID)
        }
        if let error {
            if case WorkoutLibraryError.workoutCorrupted = error {} else {
                Issue.record("Expected workoutCorrupted, got \(error)")
            }
        }
    }

    @Test func testWorkoutMissingRequiredSummaryFieldIsReportedCorrupted() throws {
        let workout = makeWorkout()
        try store.saveWorkout(workout)

        let workoutURL = tempDir
            .appendingPathComponent("workouts")
            .appendingPathComponent("\(workout.id.uuidString).json")
        let data = try Data(contentsOf: workoutURL)
        var json = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        var summary = try #require(json["summary"] as? [String: Any])
        summary.removeValue(forKey: "totalDistanceMeters")
        json["summary"] = summary
        try JSONSerialization.data(withJSONObject: json).write(to: workoutURL, options: .atomic)

        let error = #expect(throws: (any Error).self) {
            try store.loadWorkout(id: workout.id)
        }
        if let error {
            if case WorkoutLibraryError.workoutCorrupted = error {} else {
                Issue.record("Expected workoutCorrupted, got \(error)")
            }
        }
    }

    // MARK: - Corrupt Manifest

    @Test func testCorruptManifestThrows() throws {
        try store.ensureDirectoriesExist()
        let manifestURL = tempDir.appendingPathComponent("manifest.json")
        try "{bad json".data(using: .utf8)!.write(to: manifestURL)

        let error = #expect(throws: (any Error).self) {
            try store.loadManifest()
        }
        if let error {
            if case WorkoutLibraryError.manifestCorrupted = error {} else {
                Issue.record("Expected manifestCorrupted, got \(error)")
            }
        }
    }



    // MARK: - Failed Write Does Not Destroy Prior Valid Data

    @Test func testFailedWorkoutWritePreservesPriorValidData() throws {
        // Failure injection relies on POSIX permission bits: a root process
        // (CAP_DAC_OVERRIDE) bypasses them, so the write would succeed and
        // this test would falsely fail. CI runs as a non-root user.
        if !FileWorkoutLibraryStoreTests.processIsNotRoot {
            try Test.cancel(
                Comment(
                    rawValue: "root bypasses POSIX permission bits, so 0o555 cannot inject a write failure; "
                        + "run the tests as a non-root user"
                )
            )
        }

        let workout = makeWorkout(name: "Original")
        try store.saveWorkout(workout)
        try store.saveManifest(WorkoutLibraryManifest(workoutIDs: [workout.id]))

        let workoutsDirectory = tempDir.appendingPathComponent("workouts")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: workoutsDirectory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: workoutsDirectory.path
            )
        }

        var updated = workout
        updated.metadata.name = "Updated"
        #expect(throws: (any Error).self) {
            try store.saveWorkout(updated)
        }

        let loaded = try store.loadWorkout(id: workout.id)
        #expect(loaded.metadata.name == "Original")
    }

    // MARK: - Date Round-Trip

    @Test func testDateRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = makeWorkout()
        var w = workout
        w.metadata.startDate = date
        w.metadata.endDate = date.addingTimeInterval(3600)

        try store.saveWorkout(w)
        let loaded = try store.loadWorkout(id: w.id)

        #expect(abs(loaded.metadata.startDate!.timeIntervalSince1970 - date.timeIntervalSince1970) <= 1)
        #expect(abs(loaded.metadata.endDate!.timeIntervalSince1970 - date.addingTimeInterval(3600).timeIntervalSince1970) <= 1)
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

        try store.saveWorkout(workout)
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

        try store.saveWorkout(workout)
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

        try store.saveWorkout(workout)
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

        try store.saveWorkout(workout)
        let loaded = try store.loadWorkout(id: workout.id)

        #expect(loaded.segments.count == 1)
        #expect(loaded.segments[0].type == .fastest1km)
        #expect(loaded.segments[0].title == "Fastest Kilometer")
        #expect(loaded.segments[0].paceSecondsPerKilometer == 270)
    }

    // MARK: - Permission-Based Failure Injection Guard

    /// A root process bypasses POSIX permission bits (CAP_DAC_OVERRIDE), so a
    /// read-only directory cannot force a write failure under root. Tests that
    /// inject failures this way skip instead of falsely failing when the
    /// tests run as root (`geteuid() == 0`).
    private static var processIsNotRoot: Bool {
        geteuid() != 0
    }
}
