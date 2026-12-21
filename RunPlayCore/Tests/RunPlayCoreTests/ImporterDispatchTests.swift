import Foundation
import Testing
@testable import RunPlayCore

@Suite struct ImporterDispatchTests {

    // MARK: - Extension Dispatch

    @Test func testUnsupportedExtensionThrows() {
        let url = URL(filePath: "/tmp/test.xyz")
        let error = #expect(throws: (any Error).self) {
            try WorkoutImporterFactory.importer(for: url)
        }
        if let error {
            if case WorkoutImportError.unsupportedFormat = error {} else {
                Issue.record("Expected unsupportedFormat error, got \(error)")
            }
        }
    }

    // MARK: - Supported Extensions

    @Test func testSupportedExtensionsAreTheFourImportersExtensions() {
        #expect(WorkoutImporterFactory.supportedExtensions == ["json", "gpx", "tcx", "fit"])
        // Core's watch-folder default is a separate, fixed list; keep it in step.
        #expect(WatchFolderScanPolicy.workoutFileExtensions == WorkoutImporterFactory.supportedExtensions)
    }

    // MARK: - SSRF Prevention (isFileURL guard)

    @Test func testImportersRejectNonFileURLs() {
        let importers: [WorkoutImporting] = [
            JSONWorkoutImporter(),
            GPXImporter(),
            TCXImporter(),
            FITImporter()
        ]
        let httpURL = URL(string: "https://example.com/workout.json")!
        for importer in importers {
            let error = #expect(throws: (any Error).self, "\(type(of: importer)) should reject non-file URL") {
                try importer.importWorkout(from: httpURL)
            }
            if let error {
                if case WorkoutImportError.invalidFormat = error {} else {
                    Issue.record("Expected invalidFormat error, got \(error)")
                }
            }
        }
    }

    @Test func testImportersRejectMissingFiles() {
        let importers: [WorkoutImporting] = [
            JSONWorkoutImporter(),
            GPXImporter(),
            TCXImporter(),
            FITImporter()
        ]
        let missingURL = URL(filePath: "/nonexistent/path/workout.json")
        for importer in importers {
            let error = #expect(throws: (any Error).self, "\(type(of: importer)) should reject missing file") {
                try importer.importWorkout(from: missingURL)
            }
            if let error {
                if case WorkoutImportError.fileNotFound = error {} else {
                    Issue.record("Expected fileNotFound error, got \(error)")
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
