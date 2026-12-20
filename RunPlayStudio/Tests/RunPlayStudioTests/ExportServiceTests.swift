import XCTest
import RunPlayCore
import RunPlayPlatform
@testable import RunPlayStudio

/// The bundled demo workout through every export, the PNG card included. The
/// tests of `ExportService`, `CSVRow`, `ExportFilenameBuilder` and the card
/// model's text are in RunPlayCoreTests, with the types they test.
@MainActor
final class ExportServiceTests: XCTestCase {

    let exportService = ExportService()

    // MARK: - Bundled demo export

    func testBundledDemoExportSmokeUsesSyntheticData() async throws {
        let workout = try loadFixture("sample_run.json")
        let segments = SegmentDetector.detectSegments(from: workout)

        let json = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: segments)
        let splits = try exportService.exportSplitsCSV(workout: workout)
        let segmentCSV = try exportService.exportSegmentsCSV(segments: segments)
        let combined = try exportService.exportCombinedCSV(workout: workout, segments: segments)

        XCTAssertFalse(json.data.isEmpty)
        XCTAssertFalse(splits.data.isEmpty)
        XCTAssertFalse(segmentCSV.data.isEmpty)
        XCTAssertFalse(combined.data.isEmpty)
        XCTAssertEqual(json.format, .json)
        XCTAssertEqual(splits.format, .splitsCSV)
        XCTAssertEqual(segmentCSV.format, .segmentsCSV)
        XCTAssertEqual(combined.format, .combinedCSV)

        let jsonText = try XCTUnwrap(String(data: json.data, encoding: .utf8))
        let splitsText = try XCTUnwrap(String(data: splits.data, encoding: .utf8))
        let segmentText = try XCTUnwrap(String(data: segmentCSV.data, encoding: .utf8))
        let combinedText = try XCTUnwrap(String(data: combined.data, encoding: .utf8))

        XCTAssertTrue(jsonText.contains("RunPlay Studio"))
        XCTAssertTrue(splitsText.contains("Split"))
        XCTAssertTrue(segmentText.contains("Type"))
        XCTAssertTrue(combinedText.contains("# Distance Splits"))
        XCTAssertDemoExportContainsNoPrivateMarkers(jsonText)
        XCTAssertDemoExportContainsNoPrivateMarkers(splitsText)
        XCTAssertDemoExportContainsNoPrivateMarkers(segmentText)
        XCTAssertDemoExportContainsNoPrivateMarkers(combinedText)

        let png = try await PNGExportService.exportSummaryPNG(
            workout: workout,
            segments: segments,
            configuration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            )
        )
        XCTAssertGreaterThan(png.data.count, 8)
        XCTAssertEqual(Array(png.data.prefix(8)), pngSignature)
    }

    /// The Studio half of the paused-workout export test; its JSON, split and
    /// card-text half is in RunPlayCoreTests' ExportServiceTests.
    ///
    /// Do not remove without reading #354: the second summary render in a
    /// process differs from later ones by one level in some pixels. With
    /// this export and the one above, two renders precede
    /// `ExportSummaryCardLocalizationTests`, whose byte comparison then holds.
    func testPausedWorkoutSummaryExportsAsPNG() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points = [
            RoutePoint(timestamp: start, latitude: 1, longitude: 1, distanceFromStartMeters: 0, elapsedSeconds: 0, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(180), latitude: 1.006, longitude: 1, distanceFromStartMeters: 600, elapsedSeconds: 180, routeSegmentIndex: 0),
            RoutePoint(timestamp: start.addingTimeInterval(3_180), latitude: 1.006, longitude: 1, distanceFromStartMeters: 600, elapsedSeconds: 3_180, routeSegmentIndex: 1),
            RoutePoint(timestamp: start.addingTimeInterval(3_300), latitude: 1.01, longitude: 1, distanceFromStartMeters: 1_000, elapsedSeconds: 3_300, routeSegmentIndex: 1)
        ]
        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)

        let png = try await PNGExportService.exportSummaryPNG(
            workout: workout,
            segments: [],
            configuration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            )
        )
        XCTAssertGreaterThan(png.data.count, pngSignature.count)
        XCTAssertEqual(Array(png.data.prefix(pngSignature.count)), pngSignature)
    }

    // MARK: - Helpers

    private var pngSignature: [UInt8] {
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    }

    private func loadFixture(_ relativePath: String) throws -> RunWorkout {
        let baseURL = URL(filePath: #filePath)
            .deletingLastPathComponent()  // ExportServiceTests
            .deletingLastPathComponent()  // RunPlayStudioTests
            .deletingLastPathComponent()  // Tests
            .appendingPathComponent("Resources")
        let url = baseURL.appendingPathComponent(relativePath)
        return try JSONWorkoutImporter().importWorkout(from: url)
    }

    private func XCTAssertDemoExportContainsNoPrivateMarkers(
        _ text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for marker in ["activity_", "local-workouts", "private-workouts", "23487672964"] {
            XCTAssertFalse(text.contains(marker), "Demo export contains private marker: \(marker)", file: file, line: line)
        }
    }
}
