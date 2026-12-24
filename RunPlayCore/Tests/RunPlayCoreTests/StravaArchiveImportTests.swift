import Foundation
import Testing
import ZIPFoundation
@testable import RunPlayCore

@Suite final class StravaArchiveImportTests {

    private let tempDir: URL

    init() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StravaArchive-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makeGPX(name: String, lat: Double = 37.77, lon: Double = -122.42) -> Data {
        let t0 = "2024-01-01T08:00:00Z"
        let t1 = "2024-01-01T08:00:30Z"
        let t2 = "2024-01-01T08:01:00Z"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest">
          <trk><name>\(name)</name><trkseg>
            <trkpt lat="\(lat)" lon="\(lon)"><ele>10</ele><time>\(t0)</time></trkpt>
            <trkpt lat="\(lat + 0.001)" lon="\(lon)"><ele>12</ele><time>\(t1)</time></trkpt>
            <trkpt lat="\(lat + 0.002)" lon="\(lon + 0.001)"><ele>11</ele><time>\(t2)</time></trkpt>
          </trkseg></trk>
        </gpx>
        """
        return Data(xml.utf8)
    }

    private func writeZip(
        named: String,
        root: String? = "export",
        entries: [(path: String, data: Data)]
    ) throws -> URL {
        let url = tempDir.appendingPathComponent(named)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let archive = try Archive(url: url, accessMode: .create)
        for entry in entries {
            let fullPath = root.map { "\($0)/\(entry.path)" } ?? entry.path
            try archive.addEntry(
                with: fullPath,
                type: .file,
                uncompressedSize: Int64(entry.data.count),
                provider: { position, size in
                    let start = Int(position)
                    let end = min(start + size, entry.data.count)
                    return entry.data.subdata(in: start..<end)
                }
            )
        }
        return url
    }

    private func activitiesCSV(rows: [(id: String, name: String, type: String, file: String)]) -> Data {
        var csv = "Activity ID,Activity Name,Activity Type,Activity Date,Filename\n"
        for row in rows {
            // Quote the date so embedded commas do not shift columns.
            csv += "\(row.id),\(row.name),\(row.type),\"2024-01-01T08:00:00Z\",\(row.file)\n"
        }
        return Data(csv.utf8)
    }

    // MARK: - Scan

    @Test func testRecognizedStravaArchiveWithRoot() async throws {
        let gpx = makeGPX(name: "Morning")
        let csv = activitiesCSV(rows: [
            (id: "101", name: "Morning", type: "Run", file: "activities/101.gpx")
        ])
        let zip = try writeZip(named: "strava.zip", entries: [
            ("activities.csv", csv),
            ("activities/101.gpx", gpx)
        ])

        let service = StravaArchiveService()
        let result = try await service.scanArchive(at: zip, existingWorkouts: [])
        #expect(result.isRecognizedStravaExport)
        #expect(result.candidates.count == 1)
        #expect(result.candidates[0].status == .ready)
        #expect(result.candidates[0].isSelectedByDefault)
    }

    @Test func testRejectsPlainGPXZip() async throws {
        let gpx = makeGPX(name: "Only")
        let zip = try writeZip(named: "plain.zip", root: nil, entries: [
            ("run.gpx", gpx)
        ])
        let service = StravaArchiveService()
        let result = try await service.scanArchive(at: zip, existingWorkouts: [])
        #expect(!result.isRecognizedStravaExport)
        #expect(result.rejectionMessage != nil)
    }

    /// A scan cancelled while activities.csv is parsed is cancelled, not an
    /// unsupported archive.
    @Test func testScanCancelledDuringMetadataReportsCancellation() async throws {
        let zip = try writeZip(named: "cancelled.zip", entries: [
            ("activities.csv", activitiesCSV(rows: [("1", "Run", "Run", "activities/1.gpx")])),
            ("activities/1.gpx", makeGPX(name: "Run"))
        ])
        let scan = Task {
            try await StravaArchiveService().scanArchive(at: zip, existingWorkouts: []) { update in
                if update.phase == .readingMetadata { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: WorkoutArchiveError.cancelled) { try await scan.value }
    }

    @Test func testUnsupportedCyclingUnselected() async throws {
        let gpx = makeGPX(name: "Ride")
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Ride", type: "Ride", file: "activities/1.gpx"),
            (id: "2", name: "Run", type: "Run", file: "activities/2.gpx")
        ])
        let zip = try writeZip(named: "mixed.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", gpx),
            ("activities/2.gpx", makeGPX(name: "Run", lat: 38))
        ])
        let service = StravaArchiveService()
        let result = try await service.scanArchive(at: zip, existingWorkouts: [])
        let ride = result.candidates.first { $0.providerActivityID == "1" }
        let run = result.candidates.first { $0.providerActivityID == "2" }
        #expect(ride?.status == .unsupportedActivityType)
        #expect(!(ride?.isSelectedByDefault ?? true))
        #expect(run?.status == .ready)
        #expect(run?.isSelectedByDefault ?? false)
    }

    @Test func testPathTraversalEntrySkippedAsUnsafe() async throws {
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Run", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "traversal.zip", root: nil, entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", makeGPX(name: "Run")),
            ("../../evil.gpx", makeGPX(name: "Evil", lat: 38))
        ])

        let result = try await StravaArchiveService().scanArchive(at: zip, existingWorkouts: [])

        // The traversal entry is counted as unsafe and never listed; the
        // safe activity beside it is still offered.
        #expect(result.isRecognizedStravaExport)
        #expect(result.diagnostics.entryCount == 3)
        #expect(result.diagnostics.unsafeEntryCount == 1)
        #expect(result.candidates.count == 1)
        #expect(result.candidates.first?.status == .ready)
        #expect(!(result.candidates.contains { $0.archiveRelativePath.contains("evil") }))
    }

    @Test func testIgnoresMacOSXAndPhotos() async throws {
        let gpx = makeGPX(name: "Run")
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Run", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "junk.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", gpx),
            ("__MACOSX/._activities.csv", Data([0])),
            ("photos/1.jpg", Data([0xFF, 0xD8]))
        ])
        let service = StravaArchiveService()
        let result = try await service.scanArchive(at: zip, existingWorkouts: [])
        #expect(result.isRecognizedStravaExport)
        #expect(result.diagnostics.ignoredEntryCount > 0)
    }

    @Test func testDuplicateExactArchivePathIsSurfacedAsUnsafe() async throws {
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Run", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "duplicate-path.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", makeGPX(name: "First")),
            ("activities/1.gpx", makeGPX(name: "Second", lat: 38))
        ])

        let result = try await StravaArchiveService().scanArchive(at: zip, existingWorkouts: [])
        #expect(result.isRecognizedStravaExport)
        #expect(result.candidates.first?.status == .unsafeArchiveEntry)
        #expect(result.diagnostics.unsafeEntryCount > 0)
    }

    @Test func testScanAndImportEnforceTotalCandidateSizeLimit() async throws {
        let gpx = makeGPX(name: "Limited")
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Limited", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "size-limit.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", gpx)
        ])
        let policy = WorkoutArchiveSecurityPolicy(
            maxUncompressedEntryBytes: Int64(gpx.count * 2),
            maxTotalCandidateUncompressedBytes: Int64(gpx.count - 1)
        )
        let service = StravaArchiveService(policy: policy)
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        #expect(scan.candidates.first?.status == .exceedsResourceLimit)
        #expect(!(scan.candidates.first?.isSelectedByDefault ?? true))

        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("size-limit-lib"))
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )
        let error = await #expect(throws: WorkoutArchiveError.self) {
            _ = try await service.importCandidates(
                selection,
                from: zip,
                existingWorkouts: [],
                storeActor: WorkoutLibraryStoreActor(store: store)
            )
        }
        #expect(error?.localizedDescription.contains("total size limit") == true)
    }

    // MARK: - Import end-to-end

    @Test func testImportCorrectsElevationBeforeStagingWhenAsked() async throws {
        let csv = activitiesCSV(rows: [(id: "301", name: "Hill", type: "Run", file: "activities/301.gpx")])
        let zip = try writeZip(named: "dem.zip", entries: [
            ("activities.csv", csv),
            ("activities/301.gpx", makeGPX(name: "Hill", lat: 46.44, lon: 7.3)),
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])

        let report = try await service.importCandidates(
            WorkoutBatchImportSelection(selectedCandidateIDs: scan.candidates.map(\.id), candidates: scan.candidates),
            from: zip,
            existingWorkouts: [],
            storeActor: storeActor,
            elevationCorrection: DEMImportElevationCorrection(source: UniformDEMTiles(height: 1_234))
        )

        #expect(report.importedCount == 1)
        let record = try #require(report.items.first?.elevationCorrection)
        #expect(record.outcome == .applied)
        #expect(record.coverage.replacedRecordedPointCount == 3, "the GPX states no altitude sensor")
        let saved = try store.loadWorkout(id: try #require(report.items.first?.importedWorkoutID))
        #expect(saved.routePoints.allSatisfy { $0.demAltitudeMeters == 1_234 })
    }

    @Test func testImportValidActivitiesAndSecondImportDuplicates() async throws {
        let gpx1 = makeGPX(name: "A", lat: 37.1)
        let gpx2 = makeGPX(name: "B", lat: 37.2)
        let csv = activitiesCSV(rows: [
            (id: "201", name: "A", type: "Run", file: "activities/201.gpx"),
            (id: "202", name: "B", type: "Trail Run", file: "activities/202.gpx")
        ])
        let zip = try writeZip(named: "import.zip", entries: [
            ("activities.csv", csv),
            ("activities/201.gpx", gpx1),
            ("activities/202.gpx", gpx2)
        ])

        let libraryRoot = tempDir.appendingPathComponent("lib")
        let store = SwiftDataWorkoutLibraryStore(rootURL: libraryRoot)
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()

        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        #expect(scan.readyCount == 2)

        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )
        let report = try await service.importCandidates(
            selection,
            from: zip,
            existingWorkouts: [],
            storeActor: storeActor
        )
        #expect(report.importedCount == 2)
        #expect(!report.commitFailed)
        #expect(report.selectedWorkoutID != nil)

        let loaded = await storeActor.loadLibrary()
        guard case .workouts(let workouts, _, _, _, _) = loaded else {
            Issue.record("expected workouts"); return
        }
        #expect(workouts.count == 2)
        #expect(workouts.first?.importProvenance?.provider == .stravaBulkExport)
        #expect(workouts.first?.importProvenance?.contentSHA256 != nil)

        // Second import: zero new workouts.
        let scan2 = try await service.scanArchive(at: zip, existingWorkouts: workouts)
        #expect(scan2.duplicateCount == 2)
        let selection2 = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan2.candidates.map(\.id),
            candidates: scan2.candidates
        )
        let report2 = try await service.importCandidates(
            selection2,
            from: zip,
            existingWorkouts: workouts,
            storeActor: storeActor
        )
        #expect(report2.importedCount == 0)

        let loaded2 = await storeActor.loadLibrary()
        guard case .workouts(let workouts2, _, _, _, _) = loaded2 else {
            Issue.record("expected workouts"); return
        }
        #expect(workouts2.count == 2)
    }

    @Test func testProviderIDWithDifferentContentIsReportedAsConflict() async throws {
        let csv = activitiesCSV(rows: [
            (id: "301", name: "Original", type: "Run", file: "activities/301.gpx")
        ])
        let zip = try writeZip(named: "provider-conflict.zip", entries: [
            ("activities.csv", csv),
            ("activities/301.gpx", makeGPX(name: "Original", lat: 37.1))
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("provider-conflict-lib"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()

        let initialScan = try await service.scanArchive(at: zip, existingWorkouts: [])
        let initialSelection = WorkoutBatchImportSelection(
            selectedCandidateIDs: initialScan.candidates.map(\.id),
            candidates: initialScan.candidates
        )
        _ = try await service.importCandidates(
            initialSelection,
            from: zip,
            existingWorkouts: [],
            storeActor: storeActor
        )
        guard case .workouts(let existing, _, _, _, _) = await storeActor.loadLibrary() else {
            Issue.record("expected imported workout"); return
        }

        _ = try writeZip(named: "provider-conflict.zip", entries: [
            ("activities.csv", csv),
            ("activities/301.gpx", makeGPX(name: "Changed", lat: 38.1))
        ])
        let conflictScan = try await service.scanArchive(at: zip, existingWorkouts: existing)
        #expect(conflictScan.candidates.first?.status == .duplicate)

        let conflictSelection = WorkoutBatchImportSelection(
            selectedCandidateIDs: conflictScan.candidates.map(\.id),
            candidates: conflictScan.candidates
        )
        let report = try await service.importCandidates(
            conflictSelection,
            from: zip,
            existingWorkouts: existing,
            storeActor: storeActor
        )
        #expect(report.importedCount == 0)
        #expect(report.count(for: .providerConflict) == 1)
    }

    @Test func testImportRevalidatesEntryCountAfterArchiveChanges() async throws {
        let csv = activitiesCSV(rows: [
            (id: "401", name: "Count", type: "Run", file: "activities/401.gpx")
        ])
        let zip = try writeZip(named: "entry-count.zip", entries: [
            ("activities.csv", csv),
            ("activities/401.gpx", makeGPX(name: "Count"))
        ])
        let service = StravaArchiveService(
            policy: WorkoutArchiveSecurityPolicy(maxEntryCount: 2)
        )
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )

        _ = try writeZip(named: "entry-count.zip", entries: [
            ("activities.csv", csv),
            ("activities/401.gpx", makeGPX(name: "Count")),
            ("later-added.txt", Data("changed after scan".utf8))
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("entry-count-lib"))
        await #expect(throws: WorkoutArchiveError.tooManyEntries) {
            _ = try await service.importCandidates(
                selection,
                from: zip,
                existingWorkouts: [],
                storeActor: WorkoutLibraryStoreActor(store: store)
            )
        }
    }

    @Test func testCorruptSiblingDoesNotBlockValid() async throws {
        let good = makeGPX(name: "Good")
        let bad = Data("not a gpx".utf8)
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Good", type: "Run", file: "activities/1.gpx"),
            (id: "2", name: "Bad", type: "Run", file: "activities/2.gpx")
        ])
        let zip = try writeZip(named: "partial.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", good),
            ("activities/2.gpx", bad)
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib2"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )
        let report = try await service.importCandidates(
            selection,
            from: zip,
            existingWorkouts: [],
            storeActor: storeActor
        )
        #expect(report.importedCount == 1)
        #expect(report.count(for: .parseFailed) + report.count(for: .noGPSRoute) == 1)
    }

    /// Twelve candidates, more than the parse window: the items, the
    /// progress and the staged order are those of a serial import, whatever
    /// the policy's bound. A bound of one is a serial import.
    @Test(arguments: [1, 2, 4])
    func testImportBeyondTheParseWindowKeepsSelectionOrder(parsingConcurrency concurrency: Int) async throws {
        try await assertImportKeepsSelectionOrder(parsingConcurrency: concurrency)
    }

    /// The window is the policy's bound; the default is two.
    @Test(arguments: [1, 2, 3, 8])
    func testParseWindowIsThePolicysBound(concurrency: Int) {
        let processors = ProcessInfo.processInfo.activeProcessorCount
        #expect(StravaArchiveService().parseWindow == min(2, processors))
        let service = StravaArchiveService(policy: WorkoutArchiveSecurityPolicy(parsingConcurrency: concurrency))
        #expect(service.parseWindow == min(concurrency, processors))
    }

    @Test func testZeroParseWindowClampsToOne() {
        #expect(
            StravaArchiveService(policy: WorkoutArchiveSecurityPolicy(parsingConcurrency: 0)).parseWindow == 1
        )
    }

    private func assertImportKeepsSelectionOrder(parsingConcurrency concurrency: Int) async throws {
        let existing = makeGPX(name: "Existing", lat: 36.0)
        let preZip = try writeZip(named: "pre-\(concurrency).zip", entries: [
            ("activities.csv", activitiesCSV(rows: [(id: "900", name: "Existing", type: "Run", file: "activities/900.gpx")])),
            ("activities/900.gpx", existing),
        ])
        let storeActor = WorkoutLibraryStoreActor(store: SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib-order-\(concurrency)")))
        let service = StravaArchiveService(policy: WorkoutArchiveSecurityPolicy(parsingConcurrency: concurrency))
        let preScan = try await service.scanArchive(at: preZip, existingWorkouts: [])
        _ = try await service.importCandidates(
            WorkoutBatchImportSelection(selectedCandidateIDs: preScan.candidates.map(\.id), candidates: preScan.candidates),
            from: preZip,
            existingWorkouts: [],
            storeActor: storeActor
        )
        guard case .workouts(let library, _, _, _, _) = await storeActor.loadLibrary() else {
            Issue.record("expected the library"); return
        }

        // 3 does not parse, 6 repeats 2's content, 9 is already in the library.
        let files: [Data] = (1...12).map { number in
            switch number {
            case 3: Data("not a gpx".utf8)
            case 6: makeGPX(name: "Run 2", lat: 37.02)
            case 9: existing
            default: makeGPX(name: "Run \(number)", lat: 37.0 + Double(number) / 100)
            }
        }
        let rows = (1...12).map { (id: "\($0)", name: "Run \($0)", type: "Run", file: "activities/\($0).gpx") }
        let zip = try writeZip(
            named: "order-\(concurrency).zip",
            entries: [("activities.csv", activitiesCSV(rows: rows))]
                + files.enumerated().map { ("activities/\($0.offset + 1).gpx", $0.element) }
        )
        let scan = try await service.scanArchive(at: zip, existingWorkouts: library)
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )
        let events = ProgressLog()
        let report = try await service.importCandidates(
            selection,
            from: zip,
            existingWorkouts: library,
            storeActor: storeActor
        ) { await events.append($0) }

        let expected: [String: WorkoutArchiveCandidateStatus] = [
            "3": .parseFailed, "6": .duplicate, "9": .duplicate,
        ]
        #expect(report.items.map(\.candidateID) == selection.selectedCandidates.map(\.id))
        #expect(
            report.items.map(\.status) == selection.selectedCandidates.map { expected[$0.providerActivityID ?? ""] ?? .ready }
        )
        let staged = report.items.compactMap(\.importedWorkoutID)
        #expect(staged.count == 9)
        #expect(report.importedWorkoutIDs == staged)
        #expect(
            try SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib-order-\(concurrency)"))
            .savedState().workoutIDs.suffix(9) == staged[...]
        )

        let importing = await events.events.filter { $0.phase == .importing && $0.currentFilename != nil }
        #expect(importing.map(\.completedCount) == Array(1...12))
        #expect(importing.map(\.currentFilename) == selection.selectedCandidates.map(\.displayName))
    }

    @Test func testCancellationLeavesLibraryUnchanged() async throws {
        let gpx = makeGPX(name: "Cancel")
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Cancel", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "cancel.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", gpx)
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib3"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )

        let task = Task {
            try await service.importCandidates(
                selection,
                from: zip,
                existingWorkouts: [],
                storeActor: storeActor
            ) { _ in }
        }
        task.cancel()
        do {
            let report = try await task.value
            // Either cancelled with zero imports or completed (race) — never partial commit.
            if report.wasCancelled {
                #expect(report.importedCount == 0)
                #expect(try store.loadState() == nil)
            } else {
                #expect(report.importedCount == 0 || report.importedCount == 1)
            }
        } catch is CancellationError {
            // Thrown cancellation is also acceptable; library must stay empty.
            #expect(try store.loadState() == nil)
        }
    }

    /// A Cancel that lands as the commit begins ends as a cancelled pass, not a
    /// failed commit: the commit refuses a cancelled task before saving anything.
    @Test func testCancellingAtTheCommitReportsACancelledPassNotAFailure() async throws {
        let csv = activitiesCSV(rows: [
            (id: "1", name: "Commit", type: "Run", file: "activities/1.gpx")
        ])
        let zip = try writeZip(named: "commit-cancel.zip", entries: [
            ("activities.csv", csv),
            ("activities/1.gpx", makeGPX(name: "Commit"))
        ])
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("lib-commit-cancel"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let service = StravaArchiveService()
        let scan = try await service.scanArchive(at: zip, existingWorkouts: [])
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: scan.candidates.map(\.id),
            candidates: scan.candidates
        )

        let task = Task {
            try await service.importCandidates(
                selection,
                from: zip,
                existingWorkouts: [],
                storeActor: storeActor
            ) { progress in
                if progress.phase == .committing {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        let report = try await task.value

        #expect(report.wasCancelled)
        #expect(!report.commitFailed)
        #expect(report.errorMessage == nil)
        #expect(report.importedCount == 0)
        #expect(try store.loadState() == nil)
    }

    // MARK: - Local file URL validation

    @Test func testScanRejectsNonFileURLBeforeFilesystemAccess() async {
        let service = StravaArchiveService()
        // Network-scheme URL whose path would otherwise look like a local filesystem path.
        let remote = URL(string: "https://example.com/tmp/export.zip")!
        await #expect(throws: WorkoutArchiveError.cannotOpenArchive("Only local file URLs are supported")) {
            _ = try await service.scanArchive(at: remote, existingWorkouts: [])
        }
    }

    @Test func testImportRejectsNonFileURL() async {
        let service = StravaArchiveService()
        let remote = URL(string: "https://example.com/tmp/export.zip")!
        let store = SwiftDataWorkoutLibraryStore(rootURL: tempDir.appendingPathComponent("library-nonfile"))
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let selection = WorkoutBatchImportSelection(
            selectedCandidateIDs: [],
            candidates: []
        )
        await #expect(throws: WorkoutArchiveError.cannotOpenArchive("Only local file URLs are supported")) {
            _ = try await service.importCandidates(
                selection,
                from: remote,
                existingWorkouts: [],
                storeActor: storeActor
            ) { _ in }
        }
    }

    // MARK: - Archive URL Validation

    // Non-file-URL rejection is asserted at the service boundary — before
    // the archive is opened — by testScanRejectsNonFileURLBeforeFilesystemAccess
    // and testImportRejectsNonFileURL. The upstream ZIPFoundation 0.9.20
    // release does not itself reject non-file URL schemes in Archive init;
    // the vendored copy this package replaces carried a local patch that
    // did, and this test pinned that patch's CocoaError
    // (.fileReadUnsupportedScheme), so it was removed with the vendoring.
}

/// The progress reports of one import, in the order they arrived.
private actor ProgressLog {
    private(set) var events: [WorkoutBatchImportProgress] = []

    func append(_ event: WorkoutBatchImportProgress) {
        events.append(event)
    }
}
