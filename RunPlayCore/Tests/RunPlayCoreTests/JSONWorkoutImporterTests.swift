import Foundation
import Testing
@testable import RunPlayCore

/// `JSONWorkoutImporter` parsing: route points, the distance policy, supplied
/// route segments and recorded laps. The two bundled runs are the committed
/// files `RunPlayStudio/Resources/sample_run.json` and
/// `RunPlayStudio/Resources/fixtures/comparison_park_run.json`, read by path.
@Suite struct JSONWorkoutImporterTests {

    /// The README's Route Replay and summary card show the bundled run's pace
    /// from different sources: the replay from each point's speed, the card
    /// from the timeline. Past the first minute's pick-up they must agree.
    @Test func testSampleFixtureReplayPaceMatchesItsSummaryPace() throws {
        let workout = try JSONWorkoutImporter().importWorkout(from: resourceURL("sample_run.json"))
        validateWorkout(workout)
        #expect(workout.qualityDiagnostics.invalidSourceSpeedSampleCount == 0)

        let summaryPace = workout.summary.averagePaceSecondsPerKilometer
        let sampler = WorkoutVideoReplaySampler(workout: workout)
        // The 15-second replay the README GIF is cut from: 450 frames at 30 fps.
        let plan = try WorkoutVideoFramePlan(
            frameCount: 450,
            framesPerSecond: 30,
            sourceTotalElapsedSeconds: sampler.totalElapsedSeconds
        )
        var checkedFrameCount = 0
        var framesWithoutPace: [Int] = []
        var worst = (frameIndex: -1, pace: summaryPace)
        for frameIndex in 0..<plan.frameCount {
            let frame = sampler.sample(frameIndex: frameIndex, plan: plan)
            guard frame.sourceElapsedSeconds >= 60 else { continue }
            checkedFrameCount += 1
            guard let pace = frame.activePaceSecondsPerKilometer else {
                framesWithoutPace.append(frameIndex)
                continue
            }
            if abs(pace - summaryPace) > abs(worst.pace - summaryPace) {
                worst = (frameIndex, pace)
            }
        }
        #expect(checkedFrameCount > plan.frameCount * 9 / 10)
        #expect(framesWithoutPace == [])
        #expect(abs(worst.pace - summaryPace) <= 10, "worst frame: \(worst.frameIndex)")
    }

    /// The export card and the replay video read the run's date from its
    /// metadata, which a JSON file may leave out.
    @Test func testARunWithoutAStartDateStartsAtItsFirstPoint() throws {
        let json = Data("""
            {"routePoints": [
                {"timestamp": "2026-10-04T06:30:00Z", "latitude": 1.30, "longitude": 103.80},
                {"timestamp": "2026-10-04T06:30:30Z", "latitude": 1.301, "longitude": 103.80}
            ]}
            """.utf8)
        let workout = try JSONWorkoutImporter().importWorkout(from: json)
        #expect(workout.metadata.startDate == workout.routePoints.first?.timestamp)
        let card = ExportSummaryCardModel(
            workout: workout, segments: [], locale: Locale(identifier: "en_US"), timeZone: .gmt
        )
        #expect(card.dateText.contains("2026"))
    }

    @Test func testComparisonFixtureLoads() throws {
        let resourcesURL = resourceURL("fixtures/comparison_park_run.json")

        guard FileManager.default.fileExists(atPath: resourcesURL.path) else {
            Issue.record("comparison_park_run.json not found at \(resourcesURL.path)")
            return
        }

        let workout = try JSONWorkoutImporter().importWorkout(from: resourcesURL)
        validateWorkout(workout)
        #expect(workout.displayName == "Morning Park Progression Run")
        #expect(workout.splits.count >= 7)
    }

    @Test func testJSONImporterParsesRoutePoints() throws {
        let json = """
        {
            "metadata": { "name": "Test Run", "activityType": "running" },
            "source": "json",
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 37.7749, "longitude": -122.4194, "altitudeMeters": 10, "distanceFromStartMeters": 0, "elapsedSeconds": 0 },
                { "timestamp": "2026-01-01T00:05:00Z", "latitude": 37.7759, "longitude": -122.4184, "altitudeMeters": 20, "distanceFromStartMeters": 1000, "elapsedSeconds": 300 }
            ]
        }
        """

        let data = Data(json.utf8)
        let importer = JSONWorkoutImporter()
        let workout = try importer.importWorkout(from: data)

        #expect(workout.routePoints.count == 2)
        #expect(abs(workout.routePoints[0].latitude - 37.7749) <= 0.0001)
        #expect(abs(workout.routePoints[1].latitude - 37.7759) <= 0.0001)
        #expect(workout.routePoints[0].distanceFromStartMeters == 0)
        #expect(workout.routePoints[1].distanceFromStartMeters == 1000)
    }

    @Test func testDistanceCalculationReturnsNonzero() throws {
        let json = """
        {
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 37.7749, "longitude": -122.4194 },
                { "timestamp": "2026-01-01T00:05:00Z", "latitude": 37.7759, "longitude": -122.4184 }
            ]
        }
        """

        let data = Data(json.utf8)
        let workout = try JSONWorkoutImporter().importWorkout(from: data)

        #expect(workout.summary.totalDistanceMeters > 0)

        // Pace should be positive and finite
        let pace = workout.summary.averagePaceSecondsPerKilometer
        #expect(pace > 0, "Pace should be positive")
        #expect(pace.isFinite, "Pace should be finite")
        #expect(!pace.isNaN, "Pace should not be NaN")
    }

    @Test func testMixedSuppliedDistancesAreRecomputedInsteadOfMixed() throws {
        let json = """
        {
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 37.7749, "longitude": -122.4194, "distanceFromStartMeters": 1000 },
                { "timestamp": "2026-01-01T00:01:00Z", "latitude": 37.7759, "longitude": -122.4184 },
                { "timestamp": "2026-01-01T00:02:00Z", "latitude": 37.7769, "longitude": -122.4174, "distanceFromStartMeters": 500 }
            ]
        }
        """

        let workout = try JSONWorkoutImporter().importWorkout(from: Data(json.utf8))

        let firstDistance = try #require(workout.routePoints.first?.distanceFromStartMeters)
        #expect(abs(firstDistance - 0) <= 0.001)
        for index in 1..<workout.routePoints.count {
            #expect(
                workout.routePoints[index].distanceFromStartMeters >= workout.routePoints[index - 1].distanceFromStartMeters
            )
        }
    }

    @Test func testInvalidSegmentMakesCompleteJSONDistanceSeriesFallBackAsAWhole() throws {
        let json = """
        {
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 1.0000, "longitude": 103.0, "distanceFromStartMeters": 0, "routeSegmentIndex": 0 },
                { "timestamp": "2026-01-01T00:00:10Z", "latitude": 1.0002, "longitude": 103.0, "distanceFromStartMeters": 100, "routeSegmentIndex": 0 },
                { "timestamp": "2026-01-01T00:00:20Z", "latitude": 1.0004, "longitude": 103.0, "distanceFromStartMeters": 100, "routeSegmentIndex": 1 },
                { "timestamp": "2026-01-01T00:00:30Z", "latitude": 1.0006, "longitude": 103.0, "distanceFromStartMeters": 50, "routeSegmentIndex": 1 }
            ]
        }
        """

        let workout = try JSONWorkoutImporter().importWorkout(from: Data(json.utf8))

        #expect(workout.routeDistanceSource == .coordinateDerived)
        #expect(
            workout.routeDistanceProvenance.segmentSources == [.coordinateDerived, .coordinateDerived]
        )
    }

    @Test func testInvalidCoordinateIsCountedInPersistedQualityDiagnostics() throws {
        let json = """
        {
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 1.0, "longitude": 103.0 },
                { "timestamp": "2026-01-01T00:00:10Z", "latitude": 91.0, "longitude": 103.0 },
                { "timestamp": "2026-01-01T00:00:20Z", "latitude": 1.0002, "longitude": 103.0 }
            ]
        }
        """

        let workout = try JSONWorkoutImporter().importWorkout(from: Data(json.utf8))

        #expect(workout.routePoints.count == 2)
        #expect(workout.qualityDiagnostics.invalidCoordinatePointCount == 1)
    }

    @Test func testRouteSegmentsPreservePauseAwareClocksAndGlobalDistance() throws {
        let json = """
        {
            "metadata": { "name": "Paused JSON Run", "activityType": "running" },
            "routePoints": [
                { "timestamp": "2026-01-01T00:00:00Z", "latitude": 1.0, "longitude": 1.0, "distanceFromStartMeters": 0, "routeSegmentIndex": 0 },
                { "timestamp": "2026-01-01T00:03:00Z", "latitude": 1.006, "longitude": 1.0, "distanceFromStartMeters": 600, "routeSegmentIndex": 0 },
                { "timestamp": "2026-01-01T00:53:00Z", "latitude": 1.006, "longitude": 1.0, "distanceFromStartMeters": 600, "routeSegmentIndex": 1 },
                { "timestamp": "2026-01-01T00:55:00Z", "latitude": 1.01, "longitude": 1.0, "distanceFromStartMeters": 1000, "routeSegmentIndex": 1 }
            ]
        }
        """

        let workout = try JSONWorkoutImporter().importWorkout(from: Data(json.utf8))

        #expect(workout.routePoints.map(\.routeSegmentIndex) == [0, 0, 1, 1])
        #expect(workout.routePoints.map(\.distanceFromStartMeters) == [0, 600, 600, 1_000])
        #expect(abs(workout.summary.totalElapsedSeconds - 3_300) <= 0.001)
        #expect(abs(workout.summary.totalActiveSeconds - 300) <= 0.001)
        #expect(abs(workout.summary.totalPausedSeconds - 3_000) <= 0.001)
        #expect(workout.splits.count == 1)
    }

    @Test func testNativeJSONRecordedLapRoundTripsAndReanalyzes() throws {
        let workout = try JSONWorkoutImporter().importWorkout(from: nativeWorkoutJSON())

        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLaps[0].trigger == .manual)
        #expect(abs(workout.recordedLaps[0].distanceMeters - 1_000) <= 0.001)
        #expect(workout.recordedLaps[0].reportedMetrics?.rawIntensityValue == "Active")
    }

    @Test func testMalformedOptionalJSONLapDoesNotRejectValidRoute() throws {
        let validData = try nativeWorkoutJSON()
        var object = try #require(
            JSONSerialization.jsonObject(with: validData) as? [String: Any]
        )
        var laps = try #require(object["recordedLaps"] as? [[String: Any]])
        laps.append(["lapIndex": "not-an-integer"])
        object["recordedLaps"] = laps

        let workout = try JSONWorkoutImporter().importWorkout(
            from: JSONSerialization.data(withJSONObject: object)
        )

        #expect(workout.routePoints.count == 2)
        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLapDiagnostics.sourceLapCount == 2)
        #expect(workout.recordedLapDiagnostics.importedLapCount == 1)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(workout.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }

    @Test func testMalformedRecordedLapContainerDoesNotRejectValidRoute() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: nativeWorkoutJSON()) as? [String: Any]
        )
        object["recordedLaps"] = ["unexpected": true]

        let workout = try JSONWorkoutImporter().importWorkout(
            from: JSONSerialization.data(withJSONObject: object)
        )

        #expect(workout.routePoints.count == 2)
        #expect(workout.recordedLaps.isEmpty)
        #expect(workout.recordedLapDiagnostics.sourceLapCount == 1)
        #expect(workout.recordedLapDiagnostics.importedLapCount == 0)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(workout.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }

    // MARK: - Helpers

    private func resourceURL(_ path: String) -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayCore
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent(path)
    }

    private func nativeWorkoutJSON() throws -> Data {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let routePoints = [
            RoutePoint(
                timestamp: start,
                latitude: 1,
                longitude: 103,
                distanceFromStartMeters: 0,
                elapsedSeconds: 0
            ),
            RoutePoint(
                timestamp: start.addingTimeInterval(300),
                latitude: 1.001,
                longitude: 103,
                distanceFromStartMeters: 1_000,
                elapsedSeconds: 300
            )
        ]
        let lap = RecordedLap(
            lapIndex: 1,
            source: .json,
            trigger: .manual,
            sourceStartDate: start,
            sourceEndDate: start.addingTimeInterval(300),
            startElapsedSeconds: 0,
            endElapsedSeconds: 300,
            startDistanceMeters: 0,
            endDistanceMeters: 1_000,
            elapsedSeconds: 300,
            activeSeconds: 300,
            movingSeconds: 300,
            reportedMetrics: RecordedLapReportedMetrics(
                elapsedSeconds: 300,
                distanceMeters: 1_000,
                rawIntensityValue: "Active",
                rawTriggerValue: "Manual"
            )
        )
        let workout = RunWorkout(
            source: .json,
            routePoints: routePoints,
            recordedLaps: [lap]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(workout)
    }

    private func validateWorkout(_ workout: RunWorkout) {
        #expect(!workout.routePoints.isEmpty, "Workout should have route points")
        #expect(workout.summary.totalDistanceMeters > 0, "Distance should be > 0")
        #expect(workout.summary.totalElapsedSeconds > 0, "Elapsed time should be > 0")

        // Verify no NaN or infinity
        #expect(!workout.summary.totalDistanceMeters.isNaN)
        #expect(!workout.summary.totalDistanceMeters.isInfinite)
        #expect(!workout.summary.averagePaceSecondsPerKilometer.isNaN)
        #expect(!workout.summary.averagePaceSecondsPerKilometer.isInfinite)

        // Verify splits exist
        #expect(!workout.splits.isEmpty, "Workout should have splits")
    }

    @Test func testJSONImportDoesNotImportDerivedDEMAltitude() throws {
        let json = #"""
        {"source": "json", "routePoints": [
          {"timestamp": "2026-01-01T10:00:00Z", "latitude": 37.7749, "longitude": -122.4194, "altitudeMeters": 12, "demAltitudeMeters": 30},
          {"timestamp": "2026-01-01T10:00:05Z", "latitude": 37.7750, "longitude": -122.4194, "altitudeMeters": 13, "demAltitudeMeters": 31}
        ]}
        """#
        let workout = try JSONWorkoutImporter().importWorkout(from: Data(json.utf8))

        #expect(workout.routePoints.map(\.altitudeMeters) == [12, 13])
        #expect(
            workout.routePoints.allSatisfy { $0.demAltitudeMeters == nil },
            "DEM elevation depends on the user's local tiles and is recomputed, never imported"
        )
    }
}
