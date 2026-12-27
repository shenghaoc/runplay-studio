import Foundation
import Testing
@testable import RunPlayCore

/// `FITImporter` end to end: one container in, one workout or one error out.
/// The parser, session selection, attribution and the multi-session service
/// have their own suites; these tests cover what only the importer does.
@Suite final class FITImporterTests {

    private let importer = FITImporter()
    private var tempURLs: [URL] = []

    deinit {
        for url in tempURLs {
            try? FileManager.default.removeItem(at: url)
        }
        tempURLs = []
    }

    // MARK: - Error Handling

    /// Boundary: no source bytes. The parser's own error reaches the caller
    /// as an import parsing error.
    @Test func testEmptyFileThrows() throws {
        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: Data())
        }
        if let error {
            if case FITError.emptyFile = error {} else {
                Issue.record("Expected emptyFile, got \(error)")
            }
        }

        let url = try writeTempFIT(data: Data())
        let error2 = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: url)
        }
        if let error2 {
            if case WorkoutImportError.parsingError = error2 {} else {
                Issue.record("Expected parsingError, got \(error2)")
            }
        }
    }

    /// A header whose length byte is neither 12 nor 14.
    @Test func testInvalidHeaderThrows() throws {
        let data = Data(repeating: 0xFF, count: 14)
        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data)
        }
        if let error {
            if case FITError.invalidHeader = error {} else {
                Issue.record("Expected invalidHeader, got \(error)")
            }
        }

        let url = try writeTempFIT(data: data)
        let error2 = #expect(throws: (any Error).self) {
            try importer.importWorkout(from: url)
        }
        if let error2 {
            if case WorkoutImportError.parsingError = error2 {} else {
                Issue.record("Expected parsingError, got \(error2)")
            }
        }
    }

    // MARK: - Valid Import

    /// One import of the ordinary fixture (records only, no session, no
    /// laps). Every assertion reads that one workout.
    @Test func testValidFixtureImports() throws {
        let url = try writeTempFIT(data: FITImporterFixtureBuilder.sampleRun())

        let workout = try importer.importWorkout(from: url)
        #expect(workout.source == .fit)
        #expect(workout.summary.totalDistanceMeters > 0)
        #expect(workout.summary.totalElapsedSeconds > 0)
        #expect(workout.recordedLaps.isEmpty)

        // Route points: ordered, in range and finite.
        let points = workout.routePoints
        #expect(points.count > 0)
        for index in points.indices.dropFirst() {
            #expect(
                points[index].timestamp.timeIntervalSince1970 >= points[index - 1].timestamp.timeIntervalSince1970,
                "Timestamps should be monotonic at index \(index)"
            )
            #expect(
                points[index].distanceFromStartMeters >= points[index - 1].distanceFromStartMeters,
                "Cumulative distance should be nondecreasing at index \(index)"
            )
        }
        for point in points {
            #expect((-90...90).contains(point.latitude), "Latitude should be valid")
            #expect((-180...180).contains(point.longitude), "Longitude should be valid")
            #expect(point.distanceFromStartMeters.isFinite)
            #expect(point.elapsedSeconds.isFinite)
        }

        // Every record field of the fixture reaches the route points.
        #expect(points.contains { $0.altitudeMeters?.isFinite == true }, "Should have altitude data")
        #expect(points.contains { $0.speedMetersPerSecond?.isFinite == true }, "Should have speed data")
        #expect(points.contains { $0.heartRateBPM?.isFinite == true }, "Should have heart rate data")
        #expect(points.contains { $0.cadence != nil }, "Should have cadence data")
        #expect(!(points.contains { $0.altitudeMeters?.isFinite == false }))
        #expect(!(points.contains { $0.speedMetersPerSecond?.isFinite == false }))
        #expect(!(points.contains { $0.heartRateBPM?.isFinite == false }))

        // The imported workout feeds splits, segment detection and
        // heart-rate route colouring.
        #expect(!workout.splits.isEmpty, "Should generate splits")
        for split in workout.splits {
            #expect(split.paceSecondsPerKilometer > 0)
            #expect(split.paceSecondsPerKilometer.isFinite)
        }

        let segments = SegmentDetector.detectSegments(from: workout)
        #expect(!segments.isEmpty, "Should detect segments")

        let profile = try RouteMetricProfileBuilder().build(
            workout: workout,
            context: WorkoutAnalysisContext(workout: workout),
            mode: .heartRate
        )
        let scale = try #require(profile.scale, "FIT HR data should be usable for coloring")
        #expect(scale.lowerBound.isFinite)
        #expect(scale.upperBound.isFinite)
        #expect(scale.lowerBound <= scale.upperBound)
        #expect(profile.intervals.contains { $0.bucket != .noData })
    }

    // MARK: - Session clock totals

    @Test func testAgreeingSessionClockTotalsProduceNoWarning() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithSession(
            elapsedSeconds: 290,
            timerSeconds: 290
        )
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        #expect(abs(workout.summary.totalElapsedSeconds - 290) <= 0.001)
        #expect(abs(workout.summary.totalActiveSeconds - 290) <= 0.001)
        #expect(workout.analysisWarnings.isEmpty)
    }

    @Test func testInconsistentSessionClockTotalsWarnWhileRouteRemainsAuthoritative() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithSession(
            elapsedSeconds: 1_000,
            timerSeconds: 900
        )
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        #expect(abs(workout.summary.totalElapsedSeconds - 290) <= 0.001)
        #expect(abs(workout.summary.totalActiveSeconds - 290) <= 0.001)
        #expect(workout.analysisWarnings.contains(.sourceElapsedTimeMismatch))
        #expect(workout.analysisWarnings.contains(.sourceActiveTimeMismatch))
    }

    // MARK: - Recorded laps

    @Test func testFITLapsPreservedFromSelectedSession() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithLaps()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        #expect(workout.recordedLaps.count == 2)
        #expect(workout.recordedLaps[0].trigger == .manual)
        #expect(workout.recordedLaps[1].trigger == .distance)
        #expect(abs((workout.recordedLaps[0].reportedMetrics?.distanceMeters ?? -1) - 2_500) <= 0.1)
        #expect(workout.recordedLaps[0].reportedMetrics?.calories == 180)
        #expect(workout.recordedLaps[1].reportedMetrics?.calories == 190)

        // Lap messages must not create route segments by themselves.
        // Without timer events, the sample remains a single continuous segment.
        let segments = Set(workout.routePoints.map(\.routeSegmentIndex))
        #expect(segments.count == 1)

        // Canonical metrics are finite and satisfy clock invariants.
        for lap in workout.recordedLaps {
            #expect(abs(lap.elapsedSeconds - (lap.activeSeconds + lap.pausedSeconds)) <= 0.001)
            #expect(abs(lap.activeSeconds - (lap.movingSeconds + lap.stoppedSeconds)) <= 0.001)
            #expect(lap.distanceMeters >= 0)
        }
    }

    @Test func testInvalidSelectedSessionStartFallsBackWithoutDiscardingLap() throws {
        let data = FITImporterFixtureBuilder.multiSessionRunWithInvalidSelectedStartAndLap()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        #expect(!workout.routePoints.isEmpty)
        #expect(workout.recordedLaps.count == 1)
        #expect(workout.recordedLaps[0].trigger == .manual)
        #expect(workout.recordedLapDiagnostics.sourceLapCount == 1)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 0)
    }

    @Test func testMalformedSelectedSessionLapIsDiagnosedWithoutRejectingRoute() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithMalformedLap()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        #expect(!workout.routePoints.isEmpty)
        #expect(workout.recordedLaps.isEmpty)
        #expect(workout.recordedLapDiagnostics.sourceLapCount == 1)
        #expect(workout.recordedLapDiagnostics.malformedLapCount == 1)
        #expect(workout.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }

    // MARK: - Shared canonical builder

    /// The direct import path and the explicit decode-by-index builder must
    /// produce identical workouts for an ordinary one-session file. If they
    /// ever diverge, direct and batch import have two implementations.
    @Test func testDirectImportMatchesExplicitSessionBuilderFieldByField() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithLaps()
        let url = try writeTempFIT(data: data)

        let direct = try importer.importWorkout(from: url)
        let decodedFile = try FITParser.parse(data: data)
        let viaBuilder = try importer.buildSession(
            index: try FITSessionMessageIndex.build(decodedFile: decodedFile),
            sessionIndex: 0,
            suggestedName: direct.metadata.name ?? "",
            provenance: direct.importProvenance
        )

        #expect(viaBuilder.source == direct.source)
        #expect(viaBuilder.metadata.name == direct.metadata.name)
        #expect(viaBuilder.metadata.activityType == direct.metadata.activityType)
        #expect(viaBuilder.metadata.startDate == direct.metadata.startDate)
        #expect(viaBuilder.metadata.endDate == direct.metadata.endDate)
        #expect(viaBuilder.metadata.deviceName == direct.metadata.deviceName)
        #expect(viaBuilder.routePoints.count == direct.routePoints.count)
        #expect(
            viaBuilder.routePoints.map(\.routeSegmentIndex) == direct.routePoints.map(\.routeSegmentIndex)
        )
        #expect(
            viaBuilder.routePoints.map(\.latitude) == direct.routePoints.map(\.latitude)
        )
        #expect(
            viaBuilder.routePoints.map(\.distanceFromStartMeters) == direct.routePoints.map(\.distanceFromStartMeters)
        )
        #expect(viaBuilder.summary == direct.summary)
        #expect(viaBuilder.splits.count == direct.splits.count)
        #expect(viaBuilder.segments.count == direct.segments.count)
        #expect(viaBuilder.recordedLaps.count == direct.recordedLaps.count)
        #expect(
            viaBuilder.recordedLaps.map(\.trigger) == direct.recordedLaps.map(\.trigger)
        )
        #expect(
            viaBuilder.recordedLaps.map(\.reportedMetrics) == direct.recordedLaps.map(\.reportedMetrics)
        )
        #expect(viaBuilder.analysisWarnings == direct.analysisWarnings)
        #expect(viaBuilder.routeDistanceSource == direct.routeDistanceSource)
        #expect(
            viaBuilder.routeDistanceProvenance.segmentSources == direct.routeDistanceProvenance.segmentSources
        )
    }

    // MARK: - Factory entry points

    @Test func testOrdinaryFITImportKeepsSingleFileProvenance() throws {
        let url = try writeTempFIT(data: FITImporterFixtureBuilder.sampleRunWithLaps())
        let workout = try WorkoutImporterFactory.importWorkout(from: url)
        #expect(workout.importProvenance?.provider == .singleFile)
        #expect(workout.importProvenance?.sourceContainerSHA256 == nil)
    }

    /// A Strava archive entry containing several running sessions must stay
    /// fail-safe: the shared data-based factory rejects it, so archive import
    /// reports the entry rather than presenting a nested review sheet.
    @Test func testMultiSessionFITThroughArchiveEntryPathIsRejected() {
        let input = WorkoutImportInput(
            data: FITMultiSessionFixtureBuilder.twoSequentialRuns(),
            fileExtension: "fit",
            suggestedName: "activity.fit"
        )
        let error = #expect(throws: (any Error).self) {
            try WorkoutImporterFactory.importWorkout(from: input)
        }
        if let error {
            if case WorkoutImportError.parsingError(let detail) = error {
                #expect(detail.contains("2 runs"), "Got: \(detail)")
            } else {
                Issue.record("Expected a parsing error, got \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func writeTempFIT(data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FITImporterTests-\(UUID().uuidString).fit")
        try data.write(to: url)
        tempURLs.append(url)
        return url
    }
}
