import Foundation
import RunPlayCore
import Testing
import UniformTypeIdentifiers
@testable import RunPlayStudio

/// The save panel's file types, and the bundled demo workout through the JSON,
/// splits, segments, combined CSV and PNG exports. The tests of
/// `ExportService`, `CSVRow`, `ExportFilenameBuilder` and the card model's text
/// are in RunPlayCoreTests, with the types they test.
@Suite struct ExportServiceTests {

    let exportService = ExportService()

    // MARK: - Save panel

    /// The save panel adds the extension only for a type the document declares.
    @Test(arguments: ExportFormat.allCases)
    func testTheSavePanelKnowsEveryFormat(_ format: ExportFormat) {
        #expect(ExportFileDocument.writableContentTypes.contains(format.contentType))
        #expect(format.contentType.preferredFilenameExtension == format.fileExtension)
    }

    @Test func testTheSavePanelKnowsVideos() {
        #expect(ExportFileDocument.writableContentTypes.contains(.mpeg4Movie))
        #expect(UTType.mpeg4Movie.preferredFilenameExtension == "mp4")
    }

    // MARK: - Bundled demo export

    @Test func testBundledDemoExportSmokeUsesSyntheticData() async throws {
        let workout = try loadFixture("sample_run.json")
        let segments = SegmentDetector.detectSegments(from: workout)

        let json = try exportService.exportWorkoutSummaryJSON(workout: workout, segments: segments)
        let splits = try exportService.exportSplitsCSV(workout: workout)
        let segmentCSV = try exportService.exportSegmentsCSV(workout: workout, segments: segments)
        let combined = try exportService.exportCombinedCSV(workout: workout, segments: segments)

        #expect(!json.data.isEmpty)
        #expect(!splits.data.isEmpty)
        #expect(!segmentCSV.data.isEmpty)
        #expect(!combined.data.isEmpty)
        #expect(json.format == .json)
        #expect(splits.format == .splitsCSV)
        #expect(segmentCSV.format == .segmentsCSV)
        #expect(combined.format == .combinedCSV)

        let jsonText = try #require(String(data: json.data, encoding: .utf8))
        let splitsText = try #require(String(data: splits.data, encoding: .utf8))
        let segmentText = try #require(String(data: segmentCSV.data, encoding: .utf8))
        let combinedText = try #require(String(data: combined.data, encoding: .utf8))

        #expect(jsonText.contains("RunPlay Studio"))
        #expect(splitsText.contains("Split"))
        #expect(segmentText.contains("Type"))
        #expect(combinedText.contains("# Distance Splits"))
        expectNoPrivateMarkers(jsonText)
        expectNoPrivateMarkers(splitsText)
        expectNoPrivateMarkers(segmentText)
        expectNoPrivateMarkers(combinedText)

        let png = try await PNGExportService.exportSummaryPNG(
            workout: workout,
            segments: segments,
            configuration: PNGSummaryExportConfiguration(
                includeMap: false,
                appearance: .light,
                routeColorMode: .solid
            )
        )
        #expect(png.data.count > 8)
        #expect(Array(png.data.prefix(8)) == pngSignature)
    }

    /// The Studio half of the paused-workout export test; its JSON, split and
    /// card-text half is in RunPlayCoreTests' ExportServiceTests.
    @Test func testPausedWorkoutSummaryExportsAsPNG() async throws {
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
        #expect(png.data.count > pngSignature.count)
        #expect(Array(png.data.prefix(pngSignature.count)) == pngSignature)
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

    private func expectNoPrivateMarkers(
        _ text: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for marker in ["activity_", "local-workouts", "private-workouts", "23487672964"] {
            #expect(!text.contains(marker), "Demo export contains private marker: \(marker)", sourceLocation: sourceLocation)
        }
    }
}
