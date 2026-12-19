import Testing
import XCTest
@testable import RunPlayCore
@testable import RunPlayPlatform

final class ImporterDispatchTests: XCTestCase {

    // MARK: - Extension Dispatch

    func testUnsupportedExtensionThrows() {
        let url = URL(filePath: "/tmp/test.xyz")
        XCTAssertThrowsError(try WorkoutImporterFactory.importer(for: url)) { error in
            guard case WorkoutImportError.unsupportedFormat = error else {
                XCTFail("Expected unsupportedFormat error, got \(error)")
                return
            }
        }
    }

    // MARK: - Supported Extensions

    func testSupportedExtensionsAreTheFourImportersExtensions() {
        XCTAssertEqual(WorkoutImporterFactory.supportedExtensions, ["json", "gpx", "tcx", "fit"])
        // Core's watch-folder default is a separate, fixed list; keep it in step.
        XCTAssertEqual(WatchFolderScanPolicy.workoutFileExtensions, WorkoutImporterFactory.supportedExtensions)
    }

    // MARK: - SSRF Prevention (isFileURL guard)

    func testImportersRejectNonFileURLs() {
        let importers: [WorkoutImporting] = [
            JSONWorkoutImporter(),
            GPXImporter(),
            TCXImporter(),
            FITImporter()
        ]
        let httpURL = URL(string: "https://example.com/workout.json")!
        for importer in importers {
            XCTAssertThrowsError(try importer.importWorkout(from: httpURL),
                                 "\(type(of: importer)) should reject non-file URL") { error in
                guard case WorkoutImportError.invalidFormat = error else {
                    XCTFail("Expected invalidFormat error, got \(error)")
                    return
                }
            }
        }
    }

    func testImportersRejectMissingFiles() {
        let importers: [WorkoutImporting] = [
            JSONWorkoutImporter(),
            GPXImporter(),
            TCXImporter(),
            FITImporter()
        ]
        let missingURL = URL(filePath: "/nonexistent/path/workout.json")
        for importer in importers {
            XCTAssertThrowsError(try importer.importWorkout(from: missingURL),
                                 "\(type(of: importer)) should reject missing file") { error in
                guard case WorkoutImportError.fileNotFound = error else {
                    XCTFail("Expected fileNotFound error, got \(error)")
                    return
                }
            }
        }
    }
}

@Suite struct ImporterDispatchCaseTests {
    /// The importer a path is expected to dispatch to.
    enum Expected: Sendable {
        case json, gpx, tcx, fit

        func matches(_ importer: any WorkoutImporting) -> Bool {
            switch self {
            case .json: importer is JSONWorkoutImporter
            case .gpx: importer is GPXImporter
            case .tcx: importer is TCXImporter
            case .fit: importer is FITImporter
            }
        }
    }

    @Test(arguments: [
        ("testJSONImporterDispatchedByExtension", "/tmp/test.json", Expected.json),
        ("testGPXImporterDispatchedByExtension", "/tmp/test.gpx", .gpx),
        ("testTCXImporterDispatchedByExtension", "/tmp/test.tcx", .tcx),
        ("testFITImporterDispatchedByExtension", "/tmp/test.fit", .fit),
        // The extension match is case-insensitive.
        ("testCaseInsensitiveExtension", "/tmp/test.JSON", .json),
    ] as [(String, String, Expected)])
    func importerDispatchedByExtension(_ name: String, _ path: String, _ expected: Expected) throws {
        let importer = try WorkoutImporterFactory.importer(for: URL(filePath: path))
        #expect(expected.matches(importer))
    }
}
