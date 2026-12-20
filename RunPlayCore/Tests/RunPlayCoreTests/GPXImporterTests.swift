import Foundation
import Testing
@testable import RunPlayCore

/// `GPXImporter` parsing: trackpoints, elevation, timestamps, segments and
/// tracks. The realistic fixture is the committed file
/// `RunPlayStudio/Resources/fixtures/realistic_5k_run.gpx`, read by path.
@Suite struct GPXImporterTests {

    // MARK: - Realistic Fixture Tests

    /// One import of the realistic fixture. Every assertion reads that one
    /// workout.
    @Test func testRealisticGPXFixtureLoads() throws {
        let url = try fixtureURL("realistic_5k_run")
        let workout = try GPXImporter().importWorkout(from: url)
        let summary = workout.summary

        // Should have parsed all trackpoints (63 points in the fixture)
        #expect(workout.routePoints.count >= 50, "Should parse at least 50 trackpoints")

        // Should have splits (5K should produce at least 4-5 splits)
        #expect(workout.splits.count >= 4, "5K run should have at least 4 splits")

        // Verify no NaN or infinity in key metrics
        #expect(!summary.totalDistanceMeters.isNaN)
        #expect(!summary.totalDistanceMeters.isInfinite)
        #expect(!summary.averagePaceSecondsPerKilometer.isNaN)
        #expect(!summary.averagePaceSecondsPerKilometer.isInfinite)

        // Distance should be roughly 5K (4000-6000 meters acceptable for synthetic data)
        #expect(summary.totalDistanceMeters > 4000, "Distance should be > 4km")
        #expect(summary.totalDistanceMeters < 6000, "Distance should be < 6km")

        // Duration should be roughly 15-25 minutes
        #expect(summary.totalElapsedSeconds > 900, "Duration should be > 15 min")
        #expect(summary.totalElapsedSeconds < 1500, "Duration should be < 25 min")

        // Pace should be plausible (4:00-8:00 min/km = 240-480 sec/km)
        let pace = summary.averagePaceSecondsPerKilometer
        #expect(pace > 240, "Pace should be > 4:00/km")
        #expect(pace < 480, "Pace should be < 8:00/km")

        // Elapsed time and cumulative distance should be non-decreasing
        for i in 1..<workout.routePoints.count {
            #expect(
                workout.routePoints[i].elapsedSeconds >= workout.routePoints[i - 1].elapsedSeconds,
                "Elapsed time should be monotonically non-decreasing at index \(i)"
            )
            #expect(
                workout.routePoints[i].distanceFromStartMeters >= workout.routePoints[i - 1].distanceFromStartMeters,
                "Cumulative distance should be non-decreasing at index \(i)"
            )
        }

        for (i, point) in workout.routePoints.enumerated() {
            // Latitude should be in valid range
            #expect(point.latitude >= -90, "Latitude out of range at index \(i)")
            #expect(point.latitude <= 90, "Latitude out of range at index \(i)")

            // Longitude should be in valid range
            #expect(point.longitude >= -180, "Longitude out of range at index \(i)")
            #expect(point.longitude <= 180, "Longitude out of range at index \(i)")

            // No NaN or infinity
            #expect(!point.latitude.isNaN, "NaN latitude at index \(i)")
            #expect(!point.longitude.isNaN, "NaN longitude at index \(i)")
            #expect(!point.latitude.isInfinite, "Infinite latitude at index \(i)")
            #expect(!point.longitude.isInfinite, "Infinite longitude at index \(i)")

            // All points should have elevation data
            #expect(point.altitudeMeters != nil, "Missing elevation at index \(i)")
            if let ele = point.altitudeMeters {
                #expect(!ele.isNaN, "NaN elevation at index \(i)")
                #expect(!ele.isInfinite, "Infinite elevation at index \(i)")
            }
        }

        // Should detect elevation changes
        #expect(workout.hasAltitudeData, "Workout should have altitude data")

        // Splits should be valid
        for (i, split) in workout.splits.enumerated() {
            #expect(split.distanceMeters > 0, "Split \(i) distance should be > 0")
            #expect(split.elapsedSeconds > 0, "Split \(i) elapsed should be > 0")
            #expect(!split.paceSecondsPerKilometer.isNaN, "Split \(i) pace should not be NaN")
            #expect(!split.paceSecondsPerKilometer.isInfinite, "Split \(i) pace should not be infinite")
        }
    }

    // MARK: - Basic GPX Parsing Tests

    @Test func testGPXImporterParsesBasicTrackpoints() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <ele>10.0</ele>
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <ele>15.0</ele>
                <time>2026-07-05T07:05:00Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 2)
        #expect(abs(workout.routePoints[0].latitude - 1.2966) <= 0.0001)
        #expect(abs(workout.routePoints[1].latitude - 1.2970) <= 0.0001)
        #expect(workout.routePoints[0].altitudeMeters == 10.0)
        #expect(workout.routePoints[1].altitudeMeters == 15.0)
        // Standard (no fractional seconds) timestamps give the duration.
        #expect(abs(workout.summary.totalElapsedSeconds - 300) <= 1)
    }

    @Test func testGPXImporterHandlesMissingElevation() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:05:00Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 2)
        #expect(workout.routePoints[0].altitudeMeters == nil)
        #expect(!workout.hasAltitudeData)
    }

    @Test func testGPXImporterInterpolatesPartialMissingTimes() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
              </trkpt>
              <trkpt lat="1.2974" lon="103.7774">
                <time>2026-07-05T07:00:20Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 3)
        #expect(abs(workout.routePoints[1].elapsedSeconds - 10) <= 0.001)
        #expect(abs(workout.routePoints[2].elapsedSeconds - 20) <= 0.001)
    }

    @Test func testGPXImporterRejectsMissingTime() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <ele>10.0</ele>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <ele>15.0</ele>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let error = #expect(throws: (any Error).self) {
            try GPXImporter().importWorkout(from: tempURL)
        }
        if let error {
            if case WorkoutImportError.missingData(let message) = error {
                #expect(message.contains("timestamps"))
            } else {
                Issue.record("Expected missingData error, got \(error)")
            }
        }
    }

    @Test func testGPXImporterThrowsOnEmptyTrack() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")

        let error = #expect(throws: (any Error).self) {
            try GPXImporter().importWorkout(from: tempURL)
        }
        if let error {
            if case WorkoutImportError.missingData = error {} else {
                Issue.record("Expected missingData error, got \(error)")
            }
        }
    }

    // MARK: - Timestamp Parsing

    @Test func testGPXFractionalTimestampParses() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00.500Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:05:00.123Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 2)
        #expect(abs(workout.summary.totalElapsedSeconds - 299.623) <= 0.01)
    }

    @Test func testGPXInvalidTimestampRejectsFile() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>not-a-date</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>also-not-a-date</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let error = #expect(throws: (any Error).self) {
            try GPXImporter().importWorkout(from: tempURL)
        }
        if let error {
            if case WorkoutImportError.missingData = error {} else {
                Issue.record("Expected missingData error, got \(error)")
            }
        }
    }

    // MARK: - Segment-Aware Tests

    @Test func testGPXMultipleSegmentsGetDistinctIndexes() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:00:10Z</time>
              </trkpt>
            </trkseg>
            <trkseg>
              <trkpt lat="1.3000" lon="103.7800">
                <time>2026-07-05T07:10:00Z</time>
              </trkpt>
              <trkpt lat="1.3010" lon="103.7810">
                <time>2026-07-05T07:10:10Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 4)
        // First segment: indexes 0, 0
        #expect(workout.routePoints[0].routeSegmentIndex == 0)
        #expect(workout.routePoints[1].routeSegmentIndex == 0)
        // Second segment: indexes 1, 1
        #expect(workout.routePoints[2].routeSegmentIndex == 1)
        #expect(workout.routePoints[3].routeSegmentIndex == 1)
    }

    @Test func testGPXWaypointsAreIgnored() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <wpt lat="1.5000" lon="103.8000">
            <name>Waypoint 1</name>
          </wpt>
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:00:10Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        // Should only contain trackpoints, not the waypoint.
        #expect(workout.routePoints.count == 2)
        #expect(abs(workout.routePoints[0].latitude - 1.2966) <= 0.0001)
    }

    @Test func testGPXNoPhantomDistanceAcrossSegments() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:00:10Z</time>
              </trkpt>
            </trkseg>
            <!-- Far-away segment (should not add GPS-gap distance) -->
            <trkseg>
              <trkpt lat="2.0000" lon="104.0000">
                <time>2026-07-05T08:00:00Z</time>
              </trkpt>
              <trkpt lat="2.0010" lon="104.0010">
                <time>2026-07-05T08:00:10Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 4)

        // Distance at segment boundary should not include the ~100km GPS gap.
        // The first segment is ~100m, second is ~150m.
        // Total should be ~250m, not ~100km.
        let totalDistance = workout.routePoints.last!.distanceFromStartMeters
        #expect(totalDistance < 1000, "Total distance should not include GPS gap (~100km)")
        #expect(totalDistance > 100, "Total distance should include both segments")
    }

    @Test func testGPXMultipleTracksGetDistinctSegmentIndexes() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk>
            <name>Track 1</name>
            <trkseg>
              <trkpt lat="1.2966" lon="103.7764">
                <time>2026-07-05T07:00:00Z</time>
              </trkpt>
              <trkpt lat="1.2970" lon="103.7770">
                <time>2026-07-05T07:00:10Z</time>
              </trkpt>
            </trkseg>
          </trk>
          <trk>
            <name>Track 2</name>
            <trkseg>
              <trkpt lat="1.3000" lon="103.7800">
                <time>2026-07-05T08:00:00Z</time>
              </trkpt>
              <trkpt lat="1.3010" lon="103.7810">
                <time>2026-07-05T08:00:10Z</time>
              </trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let data = Data(gpx.utf8)
        let tempURL = try writeTempFile(data: data, extension: "gpx")
        let workout = try GPXImporter().importWorkout(from: tempURL)

        #expect(workout.routePoints.count == 4)
        // Track 1's segment: index 0
        #expect(workout.routePoints[0].routeSegmentIndex == 0)
        #expect(workout.routePoints[1].routeSegmentIndex == 0)
        // Track 2's segment: index 1
        #expect(workout.routePoints[2].routeSegmentIndex == 1)
        #expect(workout.routePoints[3].routeSegmentIndex == 1)
    }

    // MARK: - Helpers

    // MARK: - Cancellation

    /// A parse in a cancelled task stops and throws cancellation, so a
    /// cancelled batch import does not wait for its files. The same file
    /// parses outside a cancelled task.
    @Test func testGPXParseInACancelledTaskThrowsCancellation() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><trkseg>
          <trkpt lat="37.0" lon="-122.0"><time>2024-01-01T08:00:00Z</time></trkpt>
          <trkpt lat="37.001" lon="-122.0"><time>2024-01-01T08:00:30Z</time></trkpt>
          <trkpt lat="37.002" lon="-122.0"><time>2024-01-01T08:01:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let input = WorkoutImportInput(data: Data(xml.utf8), fileExtension: "gpx", suggestedName: "Run")
        #expect(try GPXImporter().importWorkout(from: input).routePoints.count == 3)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try GPXImporter().importWorkout(from: input)
        }
        do {
            _ = try await task.value
            Issue.record("a cancelled parse must not return a workout")
        } catch {
            #expect(error is CancellationError, "\(error)")
        }
    }

    /// An inline ATTLIST DTD with a default keyword crashed XMLParser on
    /// Linux (#228). Linux is unsupported; this macOS test pins that the
    /// importer still reads the file, matching the same file without the DTD.
    @Test func testGPXWithInlineAttlistDTDImports() throws {
        let body = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1">
          <trk><trkseg>
            <trkpt lat="1.2966" lon="103.7764"><ele>10.0</ele><time>2026-07-05T07:00:00Z</time></trkpt>
            <trkpt lat="1.2970" lon="103.7770"><ele>15.0</ele><time>2026-07-05T07:05:00Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """
        let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        let dtd = "<!DOCTYPE gpx [ <!ATTLIST gpx version CDATA #REQUIRED> ]>\n"
        let plainData = Data((declaration + body).utf8)
        let dtdData = Data((declaration + dtd + body).utf8)

        let plain = try GPXImporter().importWorkout(from: writeTempFile(data: plainData, extension: "gpx"))
        let withDTD = try GPXImporter().importWorkout(from: writeTempFile(data: dtdData, extension: "gpx"))

        #expect(withDTD.routePoints.count == 2)
        #expect(withDTD.routePoints.map(\.latitude) == plain.routePoints.map(\.latitude))
        #expect(withDTD.routePoints.map(\.longitude) == plain.routePoints.map(\.longitude))
        #expect(withDTD.routePoints.map(\.timestamp) == plain.routePoints.map(\.timestamp))
    }

    private func fixtureURL(_ name: String) throws -> URL {
        let fixtureURL = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayCore
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent("fixtures")
            .appendingPathComponent("\(name).gpx")

        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            Issue.record("Fixture \(name).gpx not found at \(fixtureURL.path)")
            throw WorkoutImportError.fileNotFound(fixtureURL)
        }

        return fixtureURL
    }

    private func writeTempFile(data: Data, extension ext: String) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let tempURL = tempDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try data.write(to: tempURL)
        return tempURL
    }
}
