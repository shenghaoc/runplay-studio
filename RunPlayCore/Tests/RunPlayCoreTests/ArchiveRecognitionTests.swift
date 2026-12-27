import Foundation
import Testing
import ZIPFoundation
@testable import RunPlayCore

/// Which review an archive belongs to, decided from its entries.
@Suite final class ArchiveRecognitionTests {
    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ArchiveRecognitionTests-\(UUID().uuidString).zip")

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    private func write(_ entries: [(path: String, text: String)]) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for entry in entries {
            let data = Data(entry.text.utf8)
            try archive.addEntry(with: entry.path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
    }

    @Test(arguments: [
        (path: "apple_health_export/export.xml", text: "<HealthData/>", health: true, strava: false),
        // A translated document name is recognized by its root element.
        (path: "apple_health_export/导出.xml", text: "<HealthData/>", health: true, strava: false),
        (path: "apple_health_export/other.xml", text: "<gpx/>", health: false, strava: false),
        (path: "export_1/activities.csv", text: "Activity ID", health: false, strava: true),
        (path: "a/b/c/Activities.CSV", text: "Activity ID", health: false, strava: true),
        (path: "photos/readme.txt", text: "x", health: false, strava: false),
        (path: "photos/activities.csv", text: "Activity ID", health: false, strava: false),
    ])
    func testArchiveIsRecognizedByItsEntries(
        path: String, text: String, health: Bool, strava: Bool
    ) async throws {
        try write([(path, text)])
        #expect(try await AppleHealthArchiveService().containsHealthExport(archiveAt: url) == health)
        #expect(try await StravaArchiveService().containsActivityTable(archiveAt: url) == strava)
    }

    @Test func testAnArchiveWithTooManyEntriesIsRefusedEvenWithATable() async throws {
        try write([("activities.csv", "Activity ID"), ("a.txt", "a"), ("b.txt", "b")])
        var policy = WorkoutArchiveSecurityPolicy.default
        policy.maxEntryCount = 2
        let service = StravaArchiveService(policy: policy)
        await #expect(throws: WorkoutArchiveError.tooManyEntries) {
            try await service.containsActivityTable(archiveAt: self.url)
        }
    }

    @Test func testAFileThatIsNoArchiveThrows() async throws {
        try Data("not a zip".utf8).write(to: url)
        let reason = "It is damaged or is not a ZIP file."
        await #expect(throws: AppleHealthArchiveError.cannotOpenArchive(reason)) {
            try await AppleHealthArchiveService().containsHealthExport(archiveAt: self.url)
        }
        await #expect(throws: WorkoutArchiveError.cannotOpenArchive(reason)) {
            try await StravaArchiveService().containsActivityTable(archiveAt: self.url)
        }
    }
}
