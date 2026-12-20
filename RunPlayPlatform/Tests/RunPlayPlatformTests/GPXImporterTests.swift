import Foundation
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

/// `GPXImporter` parsing: trackpoints, elevation, timestamps, segments and
/// tracks. The realistic fixture is the committed file
/// `RunPlayStudio/Resources/fixtures/realistic_5k_run.gpx`, read by path.
final class GPXImporterTests: XCTestCase {

    // MARK: - Realistic Fixture Tests

    /// One import of the realistic fixture. Every assertion reads that one
    /// workout.
    func testRealisticGPXFixtureLoads() throws {
        let url = try fixtureURL("realistic_5k_run")
        let workout = try GPXImporter().importWorkout(from: url)
        let summary = workout.summary

        // Should have parsed all trackpoints (63 points in the fixture)
        XCTAssertGreaterThanOrEqual(workout.routePoints.count, 50, "Should parse at least 50 trackpoints")

        // Should have splits (5K should produce at least 4-5 splits)
        XCTAssertGreaterThanOrEqual(workout.splits.count, 4, "5K run should have at least 4 splits")

        // Verify no NaN or infinity in key metrics
        XCTAssertFalse(summary.totalDistanceMeters.isNaN)
        XCTAssertFalse(summary.totalDistanceMeters.isInfinite)
        XCTAssertFalse(summary.averagePaceSecondsPerKilometer.isNaN)
        XCTAssertFalse(summary.averagePaceSecondsPerKilometer.isInfinite)

        // Distance should be roughly 5K (4000-6000 meters acceptable for synthetic data)
        XCTAssertGreaterThan(summary.totalDistanceMeters, 4000, "Distance should be > 4km")
        XCTAssertLessThan(summary.totalDistanceMeters, 6000, "Distance should be < 6km")

        // Duration should be roughly 15-25 minutes
        XCTAssertGreaterThan(summary.totalElapsedSeconds, 900, "Duration should be > 15 min")
        XCTAssertLessThan(summary.totalElapsedSeconds, 1500, "Duration should be < 25 min")

        // Pace should be plausible (4:00-8:00 min/km = 240-480 sec/km)
        let pace = summary.averagePaceSecondsPerKilometer
        XCTAssertGreaterThan(pace, 240, "Pace should be > 4:00/km")
        XCTAssertLessThan(pace, 480, "Pace should be < 8:00/km")

        // Elapsed time and cumulative distance should be non-decreasing
        for i in 1..<workout.routePoints.count {
            XCTAssertGreaterThanOrEqual(
                workout.routePoints[i].elapsedSeconds,
                workout.routePoints[i - 1].elapsedSeconds,
                "Elapsed time should be monotonically non-decreasing at index \(i)"
            )
            XCTAssertGreaterThanOrEqual(
                workout.routePoints[i].distanceFromStartMeters,
                workout.routePoints[i - 1].distanceFromStartMeters,
                "Cumulative distance should be non-decreasing at index \(i)"
            )
        }

        for (i, point) in workout.routePoints.enumerated() {
            // Latitude should be in valid range
            XCTAssertGreaterThanOrEqual(point.latitude, -90, "Latitude out of range at index \(i)")
            XCTAssertLessThanOrEqual(point.latitude, 90, "Latitude out of range at index \(i)")

            // Longitude should be in valid range
            XCTAssertGreaterThanOrEqual(point.longitude, -180, "Longitude out of range at index \(i)")
            XCTAssertLessThanOrEqual(point.longitude, 180, "Longitude out of range at index \(i)")

            // No NaN or infinity
            XCTAssertFalse(point.latitude.isNaN, "NaN latitude at index \(i)")
            XCTAssertFalse(point.longitude.isNaN, "NaN longitude at index \(i)")
            XCTAssertFalse(point.latitude.isInfinite, "Infinite latitude at index \(i)")
            XCTAssertFalse(point.longitude.isInfinite, "Infinite longitude at index \(i)")

            // All points should have elevation data
            XCTAssertNotNil(point.altitudeMeters, "Missing elevation at index \(i)")
            if let ele = point.altitudeMeters {
                XCTAssertFalse(ele.isNaN, "NaN elevation at index \(i)")
                XCTAssertFalse(ele.isInfinite, "Infinite elevation at index \(i)")
            }
        }

        // Should detect elevation changes
        XCTAssertTrue(workout.hasAltitudeData, "Workout should have altitude data")

        // Splits should be valid
        for (i, split) in workout.splits.enumerated() {
            XCTAssertGreaterThan(split.distanceMeters, 0, "Split \(i) distance should be > 0")
            XCTAssertGreaterThan(split.elapsedSeconds, 0, "Split \(i) elapsed should be > 0")
            XCTAssertFalse(split.paceSecondsPerKilometer.isNaN, "Split \(i) pace should not be NaN")
            XCTAssertFalse(split.paceSecondsPerKilometer.isInfinite, "Split \(i) pace should not be infinite")
        }
    }

    // MARK: - Basic GPX Parsing Tests

    func testGPXImporterParsesBasicTrackpoints() throws {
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

        XCTAssertEqual(workout.routePoints.count, 2)
        XCTAssertEqual(workout.routePoints[0].latitude, 1.2966, accuracy: 0.0001)
        XCTAssertEqual(workout.routePoints[1].latitude, 1.2970, accuracy: 0.0001)
        XCTAssertEqual(workout.routePoints[0].altitudeMeters, 10.0)
        XCTAssertEqual(workout.routePoints[1].altitudeMeters, 15.0)
        // Standard (no fractional seconds) timestamps give the duration.
        XCTAssertEqual(workout.summary.totalElapsedSeconds, 300, accuracy: 1)
    }

    func testGPXImporterHandlesMissingElevation() throws {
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

        XCTAssertEqual(workout.routePoints.count, 2)
        XCTAssertNil(workout.routePoints[0].altitudeMeters)
        XCTAssertFalse(workout.hasAltitudeData)
    }

    func testGPXImporterInterpolatesPartialMissingTimes() throws {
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

        XCTAssertEqual(workout.routePoints.count, 3)
        XCTAssertEqual(workout.routePoints[1].elapsedSeconds, 10, accuracy: 0.001)
        XCTAssertEqual(workout.routePoints[2].elapsedSeconds, 20, accuracy: 0.001)
    }

    func testGPXImporterRejectsMissingTime() throws {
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
        XCTAssertThrowsError(try GPXImporter().importWorkout(from: tempURL)) { error in
            guard case WorkoutImportError.missingData(let message) = error else {
                XCTFail("Expected missingData error, got \(error)")
                return
            }
            XCTAssertTrue(message.contains("timestamps"))
        }
    }

    func testGPXImporterThrowsOnEmptyTrack() throws {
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

        XCTAssertThrowsError(try GPXImporter().importWorkout(from: tempURL)) { error in
            guard case WorkoutImportError.missingData = error else {
                XCTFail("Expected missingData error, got \(error)")
                return
            }
        }
    }

    // MARK: - Timestamp Parsing

    func testGPXFractionalTimestampParses() throws {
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

        XCTAssertEqual(workout.routePoints.count, 2)
        XCTAssertEqual(workout.summary.totalElapsedSeconds, 299.623, accuracy: 0.01)
    }

    func testGPXInvalidTimestampRejectsFile() throws {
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
        XCTAssertThrowsError(try GPXImporter().importWorkout(from: tempURL)) { error in
            guard case WorkoutImportError.missingData = error else {
                XCTFail("Expected missingData error, got \(error)")
                return
            }
        }
    }

    // MARK: - Segment-Aware Tests

    func testGPXMultipleSegmentsGetDistinctIndexes() throws {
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

        XCTAssertEqual(workout.routePoints.count, 4)
        // First segment: indexes 0, 0
        XCTAssertEqual(workout.routePoints[0].routeSegmentIndex, 0)
        XCTAssertEqual(workout.routePoints[1].routeSegmentIndex, 0)
        // Second segment: indexes 1, 1
        XCTAssertEqual(workout.routePoints[2].routeSegmentIndex, 1)
        XCTAssertEqual(workout.routePoints[3].routeSegmentIndex, 1)
    }

    func testGPXWaypointsAreIgnored() throws {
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
        XCTAssertEqual(workout.routePoints.count, 2)
        XCTAssertEqual(workout.routePoints[0].latitude, 1.2966, accuracy: 0.0001)
    }

    func testGPXNoPhantomDistanceAcrossSegments() throws {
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

        XCTAssertEqual(workout.routePoints.count, 4)

        // Distance at segment boundary should not include the ~100km GPS gap.
        // The first segment is ~100m, second is ~150m.
        // Total should be ~250m, not ~100km.
        let totalDistance = workout.routePoints.last!.distanceFromStartMeters
        XCTAssertLessThan(totalDistance, 1000, "Total distance should not include GPS gap (~100km)")
        XCTAssertGreaterThan(totalDistance, 100, "Total distance should include both segments")
    }

    func testGPXMultipleTracksGetDistinctSegmentIndexes() throws {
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

        XCTAssertEqual(workout.routePoints.count, 4)
        // Track 1's segment: index 0
        XCTAssertEqual(workout.routePoints[0].routeSegmentIndex, 0)
        XCTAssertEqual(workout.routePoints[1].routeSegmentIndex, 0)
        // Track 2's segment: index 1
        XCTAssertEqual(workout.routePoints[2].routeSegmentIndex, 1)
        XCTAssertEqual(workout.routePoints[3].routeSegmentIndex, 1)
    }

    // MARK: - Helpers

    // MARK: - Cancellation

    /// A parse in a cancelled task stops and throws cancellation, so a
    /// cancelled batch import does not wait for its files. The same file
    /// parses outside a cancelled task.
    func testGPXParseInACancelledTaskThrowsCancellation() async throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><trkseg>
          <trkpt lat="37.0" lon="-122.0"><time>2024-01-01T08:00:00Z</time></trkpt>
          <trkpt lat="37.001" lon="-122.0"><time>2024-01-01T08:00:30Z</time></trkpt>
          <trkpt lat="37.002" lon="-122.0"><time>2024-01-01T08:01:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let input = WorkoutImportInput(data: Data(xml.utf8), fileExtension: "gpx", suggestedName: "Run")
        XCTAssertEqual(try GPXImporter().importWorkout(from: input).routePoints.count, 3)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try GPXImporter().importWorkout(from: input)
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled parse must not return a workout")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// An inline ATTLIST DTD with a default keyword crashed XMLParser on
    /// Linux (#228). Linux is unsupported; this macOS test pins that the
    /// importer still reads the file, matching the same file without the DTD.
    func testGPXWithInlineAttlistDTDImports() throws {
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

        XCTAssertEqual(withDTD.routePoints.count, 2)
        XCTAssertEqual(withDTD.routePoints.map(\.latitude), plain.routePoints.map(\.latitude))
        XCTAssertEqual(withDTD.routePoints.map(\.longitude), plain.routePoints.map(\.longitude))
        XCTAssertEqual(withDTD.routePoints.map(\.timestamp), plain.routePoints.map(\.timestamp))
    }

    private func fixtureURL(_ name: String) throws -> URL {
        let fixtureURL = URL(filePath: #filePath)
            .deletingLastPathComponent()  // RunPlayPlatformTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RunPlayPlatform
            .deletingLastPathComponent()  // repository root
            .appendingPathComponent("RunPlayStudio")
            .appendingPathComponent("Resources")
            .appendingPathComponent("fixtures")
            .appendingPathComponent("\(name).gpx")

        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            XCTFail("Fixture \(name).gpx not found at \(fixtureURL.path)")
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
