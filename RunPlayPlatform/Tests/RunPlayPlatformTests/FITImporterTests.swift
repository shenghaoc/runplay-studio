import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// `FITImporter` end to end: one container in, one workout or one error out.
/// The parser, session selection, attribution and the multi-session service
/// have their own suites; these tests cover what only the importer does.
final class FITImporterTests: XCTestCase {

    private let importer = FITImporter()
    private var tempURLs: [URL] = []

    override func tearDown() {
        for url in tempURLs {
            try? FileManager.default.removeItem(at: url)
        }
        tempURLs = []
        super.tearDown()
    }

    // MARK: - Error Handling

    /// Boundary: no source bytes. The parser's own error reaches the caller
    /// as an import parsing error.
    func testEmptyFileThrows() throws {
        XCTAssertThrowsError(try FITParser.parse(data: Data())) { error in
            guard case FITError.emptyFile = error else {
                return XCTFail("Expected emptyFile, got \(error)")
            }
        }

        let url = try writeTempFIT(data: Data())
        XCTAssertThrowsError(try importer.importWorkout(from: url)) { error in
            guard case WorkoutImportError.parsingError = error else {
                return XCTFail("Expected parsingError, got \(error)")
            }
        }
    }

    /// A header whose length byte is neither 12 nor 14.
    func testInvalidHeaderThrows() throws {
        let data = Data(repeating: 0xFF, count: 14)
        XCTAssertThrowsError(try FITParser.parse(data: data)) { error in
            guard case FITError.invalidHeader = error else {
                return XCTFail("Expected invalidHeader, got \(error)")
            }
        }

        let url = try writeTempFIT(data: data)
        XCTAssertThrowsError(try importer.importWorkout(from: url)) { error in
            guard case WorkoutImportError.parsingError = error else {
                return XCTFail("Expected parsingError, got \(error)")
            }
        }
    }

    // MARK: - Valid Import

    /// One import of the ordinary fixture (records only, no session, no
    /// laps). Every assertion reads that one workout.
    func testValidFixtureImports() throws {
        let url = try writeTempFIT(data: FITImporterFixtureBuilder.sampleRun())

        let workout = try importer.importWorkout(from: url)
        XCTAssertEqual(workout.source, .fit)
        XCTAssertGreaterThan(workout.summary.totalDistanceMeters, 0)
        XCTAssertGreaterThan(workout.summary.totalElapsedSeconds, 0)
        XCTAssertTrue(workout.recordedLaps.isEmpty)
        XCTAssertEqual(workout.sourceStructureVersion, RunWorkout.currentSourceStructureVersion)

        // Route points: ordered, in range and finite.
        let points = workout.routePoints
        XCTAssertGreaterThan(points.count, 0)
        for index in points.indices.dropFirst() {
            XCTAssertGreaterThanOrEqual(
                points[index].timestamp.timeIntervalSince1970,
                points[index - 1].timestamp.timeIntervalSince1970,
                "Timestamps should be monotonic at index \(index)"
            )
            XCTAssertGreaterThanOrEqual(
                points[index].distanceFromStartMeters,
                points[index - 1].distanceFromStartMeters,
                "Cumulative distance should be nondecreasing at index \(index)"
            )
        }
        for point in points {
            XCTAssertTrue((-90...90).contains(point.latitude), "Latitude should be valid")
            XCTAssertTrue((-180...180).contains(point.longitude), "Longitude should be valid")
            XCTAssertTrue(point.distanceFromStartMeters.isFinite)
            XCTAssertTrue(point.elapsedSeconds.isFinite)
        }

        // Every record field of the fixture reaches the route points.
        XCTAssertTrue(points.contains { $0.altitudeMeters?.isFinite == true }, "Should have altitude data")
        XCTAssertTrue(points.contains { $0.speedMetersPerSecond?.isFinite == true }, "Should have speed data")
        XCTAssertTrue(points.contains { $0.heartRateBPM?.isFinite == true }, "Should have heart rate data")
        XCTAssertTrue(points.contains { $0.cadence != nil }, "Should have cadence data")
        XCTAssertFalse(points.contains { $0.altitudeMeters?.isFinite == false })
        XCTAssertFalse(points.contains { $0.speedMetersPerSecond?.isFinite == false })
        XCTAssertFalse(points.contains { $0.heartRateBPM?.isFinite == false })

        // The imported workout feeds splits, segment detection and
        // heart-rate route colouring.
        XCTAssertFalse(workout.splits.isEmpty, "Should generate splits")
        for split in workout.splits {
            XCTAssertGreaterThan(split.paceSecondsPerKilometer, 0)
            XCTAssertTrue(split.paceSecondsPerKilometer.isFinite)
        }

        let segments = SegmentDetector.detectSegments(from: workout)
        XCTAssertFalse(segments.isEmpty, "Should detect segments")

        let profile = try RouteMetricProfileBuilder().build(
            workout: workout,
            context: WorkoutAnalysisContext(workout: workout),
            mode: .heartRate
        )
        let scale = try XCTUnwrap(profile.scale, "FIT HR data should be usable for coloring")
        XCTAssertTrue(scale.lowerBound.isFinite)
        XCTAssertTrue(scale.upperBound.isFinite)
        XCTAssertLessThanOrEqual(scale.lowerBound, scale.upperBound)
        XCTAssertTrue(profile.intervals.contains { $0.bucket != .noData })
    }

    // MARK: - Session clock totals

    func testAgreeingSessionClockTotalsProduceNoWarning() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithSession(
            elapsedSeconds: 290,
            timerSeconds: 290
        )
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        XCTAssertEqual(workout.summary.totalElapsedSeconds, 290, accuracy: 0.001)
        XCTAssertEqual(workout.summary.totalActiveSeconds, 290, accuracy: 0.001)
        XCTAssertTrue(workout.analysisWarnings.isEmpty)
    }

    func testInconsistentSessionClockTotalsWarnWhileRouteRemainsAuthoritative() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithSession(
            elapsedSeconds: 1_000,
            timerSeconds: 900
        )
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        XCTAssertEqual(workout.summary.totalElapsedSeconds, 290, accuracy: 0.001)
        XCTAssertEqual(workout.summary.totalActiveSeconds, 290, accuracy: 0.001)
        XCTAssertTrue(workout.analysisWarnings.contains(.sourceElapsedTimeMismatch))
        XCTAssertTrue(workout.analysisWarnings.contains(.sourceActiveTimeMismatch))
    }

    // MARK: - Recorded laps

    func testFITLapsPreservedFromSelectedSession() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithLaps()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        XCTAssertEqual(workout.recordedLaps.count, 2)
        XCTAssertEqual(workout.recordedLaps[0].trigger, .manual)
        XCTAssertEqual(workout.recordedLaps[1].trigger, .distance)
        XCTAssertEqual(workout.recordedLaps[0].reportedMetrics?.distanceMeters ?? -1, 2_500, accuracy: 0.1)
        XCTAssertEqual(workout.recordedLaps[0].reportedMetrics?.calories, 180)
        XCTAssertEqual(workout.recordedLaps[1].reportedMetrics?.calories, 190)
        XCTAssertEqual(workout.sourceStructureVersion, RunWorkout.currentSourceStructureVersion)

        // Lap messages must not create route segments by themselves.
        // Without timer events, the sample remains a single continuous segment.
        let segments = Set(workout.routePoints.map(\.routeSegmentIndex))
        XCTAssertEqual(segments.count, 1)

        // Canonical metrics are finite and satisfy clock invariants.
        for lap in workout.recordedLaps {
            XCTAssertEqual(lap.elapsedSeconds, lap.activeSeconds + lap.pausedSeconds, accuracy: 0.001)
            XCTAssertEqual(lap.activeSeconds, lap.movingSeconds + lap.stoppedSeconds, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(lap.distanceMeters, 0)
        }
    }

    func testInvalidSelectedSessionStartFallsBackWithoutDiscardingLap() throws {
        let data = FITImporterFixtureBuilder.multiSessionRunWithInvalidSelectedStartAndLap()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        XCTAssertFalse(workout.routePoints.isEmpty)
        XCTAssertEqual(workout.recordedLaps.count, 1)
        XCTAssertEqual(workout.recordedLaps[0].trigger, .manual)
        XCTAssertEqual(workout.recordedLapDiagnostics.sourceLapCount, 1)
        XCTAssertEqual(workout.recordedLapDiagnostics.malformedLapCount, 0)
    }

    func testMalformedSelectedSessionLapIsDiagnosedWithoutRejectingRoute() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithMalformedLap()
        let workout = try importer.importWorkout(from: writeTempFIT(data: data))

        XCTAssertFalse(workout.routePoints.isEmpty)
        XCTAssertTrue(workout.recordedLaps.isEmpty)
        XCTAssertEqual(workout.recordedLapDiagnostics.sourceLapCount, 1)
        XCTAssertEqual(workout.recordedLapDiagnostics.malformedLapCount, 1)
        XCTAssertTrue(workout.analysisWarnings.contains(.recordedLapsMalformedSkipped))
    }

    // MARK: - Shared canonical builder

    /// The direct import path and the explicit decode-by-index builder must
    /// produce identical workouts for an ordinary one-session file. If they
    /// ever diverge, direct and batch import have two implementations again.
    func testDirectImportMatchesExplicitSessionBuilderFieldByField() throws {
        let data = FITImporterFixtureBuilder.sampleRunWithLaps()
        let url = try writeTempFIT(data: data)

        let direct = try importer.importWorkout(from: url)
        let decodedFile = try FITParser.parse(data: data)
        let viaBuilder = try importer.importSession(
            from: decodedFile,
            sessionIndex: 0,
            suggestedName: direct.metadata.name ?? "",
            provenance: direct.importProvenance
        )

        XCTAssertEqual(viaBuilder.source, direct.source)
        XCTAssertEqual(viaBuilder.metadata.name, direct.metadata.name)
        XCTAssertEqual(viaBuilder.metadata.activityType, direct.metadata.activityType)
        XCTAssertEqual(viaBuilder.metadata.startDate, direct.metadata.startDate)
        XCTAssertEqual(viaBuilder.metadata.endDate, direct.metadata.endDate)
        XCTAssertEqual(viaBuilder.metadata.deviceName, direct.metadata.deviceName)
        XCTAssertEqual(viaBuilder.routePoints.count, direct.routePoints.count)
        XCTAssertEqual(
            viaBuilder.routePoints.map(\.routeSegmentIndex),
            direct.routePoints.map(\.routeSegmentIndex)
        )
        XCTAssertEqual(
            viaBuilder.routePoints.map(\.latitude),
            direct.routePoints.map(\.latitude)
        )
        XCTAssertEqual(
            viaBuilder.routePoints.map(\.distanceFromStartMeters),
            direct.routePoints.map(\.distanceFromStartMeters)
        )
        XCTAssertEqual(viaBuilder.summary, direct.summary)
        XCTAssertEqual(viaBuilder.splits.count, direct.splits.count)
        XCTAssertEqual(viaBuilder.segments.count, direct.segments.count)
        XCTAssertEqual(viaBuilder.recordedLaps.count, direct.recordedLaps.count)
        XCTAssertEqual(
            viaBuilder.recordedLaps.map(\.trigger),
            direct.recordedLaps.map(\.trigger)
        )
        XCTAssertEqual(
            viaBuilder.recordedLaps.map(\.reportedMetrics),
            direct.recordedLaps.map(\.reportedMetrics)
        )
        XCTAssertEqual(viaBuilder.analysisWarnings, direct.analysisWarnings)
        XCTAssertEqual(viaBuilder.normalizationVersion, direct.normalizationVersion)
        XCTAssertEqual(viaBuilder.analysisVersion, direct.analysisVersion)
        XCTAssertEqual(viaBuilder.sourceStructureVersion, direct.sourceStructureVersion)
        XCTAssertEqual(viaBuilder.routeDistanceSource, direct.routeDistanceSource)
        XCTAssertEqual(
            viaBuilder.routeDistanceProvenance.segmentSources,
            direct.routeDistanceProvenance.segmentSources
        )
    }

    // MARK: - Factory entry points

    func testOrdinaryFITImportKeepsSingleFileProvenance() throws {
        let url = try writeTempFIT(data: FITImporterFixtureBuilder.sampleRunWithLaps())
        let workout = try WorkoutImporterFactory.importWorkout(from: url)
        XCTAssertEqual(workout.importProvenance?.provider, .singleFile)
        XCTAssertNil(workout.importProvenance?.sourceContainerSHA256)
    }

    /// A Strava archive entry containing several running sessions must stay
    /// fail-safe: the shared data-based factory rejects it, so archive import
    /// reports the entry rather than presenting a nested review sheet.
    func testMultiSessionFITThroughArchiveEntryPathIsRejected() {
        let input = WorkoutImportInput(
            data: FITMultiSessionFixtureBuilder.twoSequentialRuns(),
            fileExtension: "fit",
            suggestedName: "activity.fit"
        )
        XCTAssertThrowsError(try WorkoutImporterFactory.importWorkout(from: input)) { error in
            guard case WorkoutImportError.parsingError(let detail) = error else {
                return XCTFail("Expected a parsing error, got \(error)")
            }
            XCTAssertTrue(detail.contains("2 runs"), "Got: \(detail)")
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
