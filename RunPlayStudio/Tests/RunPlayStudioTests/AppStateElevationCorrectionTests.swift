import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import RunPlayCore
import Testing
@testable import RunPlayStudio

/// Settings → Elevation: choosing the tile folder, correcting new imports,
/// the library pass, and refreshing what shows elevation. Tiles are real
/// Terrarium PNGs on disk; the route sits in tile (2131, 1450) at zoom 12.
@MainActor
@Suite final class AppStateElevationCorrectionTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AppStateElevation-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Folder

    @Test func testChoosingAFolderSavesItOpensItAndArmsImports() throws {
        let tiles = try writeTileBlock(height: 612)
        let settingsStore = FileDEMTileSettingsStore(rootURL: root.appendingPathComponent("library"))
        let appState = AppState(demSettingsStore: settingsStore, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: tiles) == nil)

        #expect(appState.elevationCorrection.demFolderStatus == .ready)
        let folder = try #require(appState.elevationCorrection.demTileSettings.folder)
        #expect(folder.availableZooms == [12])
        #expect(folder.zoom == 12)
        #expect(folder.tileSize == 4)
        #expect(settingsStore.loadOrDefault() == appState.elevationCorrection.demTileSettings, "saved beside the library")
        #expect(appState.elevationCorrection.demImportCorrection != nil, "new imports are corrected by default")

        appState.elevationCorrection.setDEMCorrectsNewImports(false)
        #expect(appState.elevationCorrection.demImportCorrection == nil)
        #expect(!settingsStore.loadOrDefault().correctsNewImports)

        appState.elevationCorrection.forgetDEMTileFolder()
        #expect(appState.elevationCorrection.demFolderStatus == .notChosen)
        #expect(settingsStore.loadOrDefault().folder == nil)
    }

    @Test func testAFolderWithoutTilesIsRefusedAndAMissingOneIsReported() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: root) != nil)
        #expect(appState.elevationCorrection.demTileSettings.folder == nil)

        let tiles = try writeTileBlock(height: 5)
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: tiles) == nil)
        try FileManager.default.removeItem(at: tiles)
        appState.elevationCorrection.openDEMTileFolder()
        guard case .unavailable = appState.elevationCorrection.demFolderStatus else {
            Issue.record("a vanished folder is reported, not silently dropped")
            return
        }
        #expect(appState.elevationCorrection.demImportCorrection == nil)
    }

    // MARK: - Imports

    @Test func testImportedRunsAreCorrectedBeforeTheyAreSaved() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)) == nil)

        await appState.imports.importWorkout(from: try writeGPX())

        let workout = try #require(appState.selectedWorkout)
        #expect(workout.demElevationCorrection?.outcome == .applied)
        #expect(workout.routePoints.allSatisfy { $0.demAltitudeMeters == 612 })
        #expect(try store.loadWorkout(id: workout.id).demElevationCorrection?.outcome == .applied)
        #expect(
            recorder.messages.last == "Imported run.gpx. Elevation corrected from DEM tiles covering 100% of the route, "
                + "replacing recorded altitude from an unstated sensor."
        )
    }

    // MARK: - Library pass

    @Test func testLibraryPassCorrectsEarlierImportsAndRefreshesTheSelectedRun() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let imported = try #require(appState.selectedWorkout)
        #expect(imported.demElevationCorrection == nil, "no folder at import time")
        let staleContext = appState.analysisContext(for: imported)
        #expect(staleContext.elevationProfile.sourceCounts.demPointCount == 0)

        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)) == nil)
        #expect(appState.elevationCorrection.demUncorrectedCount == 1)
        appState.elevationCorrection.correctLibraryElevation()
        try await waitForPass(appState)

        guard case .finished(let summary) = appState.elevationCorrection.demCorrectionPassState else {
            Issue.record("the pass reports what it did")
            return
        }
        #expect(summary == "Corrected 1 run; 0 runs needed no change.")
        #expect(recorder.messages.last == "Elevation correction finished. Corrected 1 run; 0 runs needed no change.")
        let corrected = try #require(appState.selectedWorkout)
        #expect(corrected.demElevationCorrection?.outcome == .applied)
        let listed = try #require(appState.workouts.first)
        #expect(listed.demElevationCorrection?.coverage == corrected.demElevationCorrection?.coverage)
        #expect(listed.summary == corrected.summary)
        #expect(appState.elevationCorrection.demUncorrectedCount == 0)
        #expect(
            appState.analysisContext(for: corrected).elevationProfile.sourceCounts.demPointCount == corrected.routePoints.count,
            "the cached context is rebuilt from DEM elevation"
        )
        #expect(try store.loadWorkout(id: corrected.id).demElevationCorrection?.outcome == .applied)
    }

    @Test func testElevationChangesRefreshTheRecordBadges() throws {
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let revision = appState.personalRecordsLibraryRevision
        appState.applyElevationChanges([RunWorkout(routePoints: [])])
        #expect(appState.personalRecordsLibraryRevision == revision + 1, "biggest ascent may have changed")
        appState.applyElevationChanges([])
        #expect(appState.personalRecordsLibraryRevision == revision + 1, "nothing changed, nothing refreshed")
    }

    /// A library pass that corrects nothing hands `finishElevationPass` an
    /// empty set, so `AppState` publishes nothing: the pass end reaches the
    /// focused Workout-menu commands only if building them reads the pass state.
    @Test func testSkippedPassRefreshesTheWorkoutMenuCommands() async throws {
        let (releases, release) = AsyncStream<Void>.makeStream()
        let (appState, _, _) = try makeLibraryAppState(
            elevationStore: { HeldElevationPassStore(store: $0, releases: releases) }
        )
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)) == nil)
        await appState.imports.importWorkout(from: try writeGPX())
        let workout = try #require(appState.selectedWorkout)
        #expect(workout.demElevationCorrection?.outcome == .applied, "corrected at import, so the pass skips it")

        let view = WorkoutDetailView(workout: workout, appState: appState)
        var finishedAvailability: [Bool] = []
        var runningAvailability: [Bool] = []
        let recorder = ObservationRecorder()
        recorder.start(
            read: { _ = view.elevationActions },
            onChange: {
                let canCorrect = view.elevationActions.canCorrect()
                if case .finished = appState.elevationCorrection.demCorrectionPassState {
                    finishedAvailability.append(canCorrect)
                } else {
                    runningAvailability.append(canCorrect)
                }
            }
        )
        defer { recorder.cancel() }

        #expect(view.elevationActions.canCorrect())
        appState.elevationCorrection.correctLibraryElevation()
        #expect(!view.elevationActions.canCorrect(), "Correct Elevation is off while the pass runs")
        // The pass is held until the recorder has handled its start and is
        // observing again, so the second callback can come only from its end.
        for _ in 0..<1_000 where runningAvailability.isEmpty { await Task.yield() }
        #expect(runningAvailability == [false], "no refresh during the pass turns the command on")
        #expect(finishedAvailability.isEmpty)
        release.finish()
        try await waitForPass(appState)
        for _ in 0..<1_000 where finishedAvailability.isEmpty { await Task.yield() }

        guard case .finished(let summary) = appState.elevationCorrection.demCorrectionPassState else {
            Issue.record("the pass reports what it did")
            return
        }
        #expect(summary == "Corrected 0 runs; 1 run needed no change.")
        #expect(runningAvailability.count == 1)
        #expect(finishedAvailability == [true], "the pass end refreshes the menu, which turns the command back on")
    }

    // MARK: - One run

    @Test func testUseRecordedElevationAndCorrectingAgainForOneRun() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)) == nil)
        await appState.imports.importWorkout(from: try writeGPX())
        let corrected = try #require(appState.selectedWorkout)
        #expect(appState.elevationCorrection.canCorrectElevation(of: corrected))
        #expect(!appState.elevationCorrection.usesRecordedElevation(corrected))

        await appState.elevationCorrection.setUsesRecordedElevation(true, for: corrected)

        let recorded = try #require(appState.selectedWorkout)
        #expect(appState.elevationCorrection.usesRecordedElevation(recorded))
        #expect(!appState.elevationCorrection.canCorrectElevation(of: recorded), "Correct Elevation is off while recorded is chosen")
        #expect(recorded.routePoints.allSatisfy { $0.demAltitudeMeters == nil })
        #expect(appState.workouts.first?.demElevationCorrection?.outcome == .optedOut)
        #expect(try store.loadWorkout(id: recorded.id).demElevationCorrection?.outcome == .optedOut)
        #expect(recorder.messages.last == "Using recorded elevation for this run.")
        #expect(
            appState.analysisContext(for: recorded).elevationProfile.sourceCounts.demPointCount == 0,
            "the chart reads recorded altitude again"
        )

        await appState.elevationCorrection.setUsesRecordedElevation(false, for: recorded)
        let again = try #require(appState.selectedWorkout)
        #expect(again.demElevationCorrection?.outcome == .applied, "corrected again while the folder is open")

        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 700)) == nil)
        await appState.elevationCorrection.correctElevation(of: again)
        #expect(try #require(appState.selectedWorkout).routePoints.allSatisfy { $0.demAltitudeMeters == 700 })
    }

    /// Workout ▸ Correct Elevation from the Overview tab: the result shows
    /// in the run's detail view, not only in a VoiceOver announcement.
    @Test func testCorrectingOneRunPublishesItsResultForTheDetailView() async throws {
        let (appState, _, recorder) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let run = try #require(appState.selectedWorkout)
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileAwayFromTheRoute()) == nil)
        #expect(appState.elevationCorrection.canCorrectElevation(of: run))

        await appState.elevationCorrection.correctElevation(of: run)

        let summary = "Elevation not corrected: no DEM tile covers this route."
        #expect(recorder.messages.last == summary, "the announcement is unchanged")
        #expect(
            appState.elevationCorrection.singleRunCorrectionStatus == SingleRunElevationStatus(workoutID: run.id, message: summary)
        )
        #expect(appState.elevationCorrection.singleRunCorrectionMessage(for: run.id) == summary)
        #expect(appState.elevationCorrection.singleRunCorrectionMessage(for: UUID()) == nil, "only that run shows it")

        appState.elevationCorrection.dismissSingleRunCorrectionStatus()
        #expect(appState.elevationCorrection.singleRunCorrectionMessage(for: run.id) == nil)
    }

    /// A library pass that corrects the run again supersedes the one-run
    /// result, so the detail view stops showing it.
    @Test func testLibraryPassThatCorrectsTheRunClearsItsOneRunResult() async throws {
        let (appState, _, _) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let run = try #require(appState.selectedWorkout)
        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileAwayFromTheRoute()) == nil)
        await appState.elevationCorrection.correctElevation(of: run)
        #expect(appState.elevationCorrection.singleRunCorrectionStatus?.workoutID == run.id)

        #expect(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)) == nil)
        appState.elevationCorrection.correctLibraryElevation()
        try await waitForPass(appState)

        #expect(appState.workouts.first?.demElevationCorrection?.outcome == .applied, "the pass changed this run")
        #expect(appState.elevationCorrection.singleRunCorrectionStatus == nil)
    }

    @Test func testCachedContextNeverOutlivesAnElevationChange() throws {
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let points = (0..<20).map { index in
            RoutePoint(
                timestamp: Date(timeIntervalSinceReferenceDate: Double(index)),
                latitude: 46.44 + Double(index) * 0.0001,
                longitude: 7.3,
                altitudeMeters: 100,
                distanceFromStartMeters: Double(index) * 11,
                elapsedSeconds: Double(index)
            )
        }
        let recorded = RunWorkout(routePoints: points)
        _ = appState.analysisContext(for: recorded)
        #expect(appState.cachedAnalysisContext(for: recorded) != nil)

        var corrected = recorded
        for index in corrected.routePoints.indices { corrected.routePoints[index].demAltitudeMeters = 300 }
        corrected.demElevationCorrection = DEMElevationCorrection(
            outcome: .applied,
            tileSet: DEMTileSetIdentity(folderID: UUID(), zoom: 12, tileSize: 4),
            correctedAt: Date()
        )
        #expect(appState.cachedAnalysisContext(for: corrected) == nil, "same point IDs, different elevation")
    }

    // MARK: - Report wording

    @Test func testReportTextNamesCoverageOnlyWhenTheImportCorrected() {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 10
        coverage.sampledPointCount = 9
        coverage.missingTilePointCount = 1
        let applied = DEMElevationCorrection(outcome: .applied, tileSet: nil, correctedAt: Date(), coverage: coverage)

        #expect(DEMImportReportText.itemDetail(applied, correctsElevation: true) == "DEM tiles cover 90%")
        #expect(DEMImportReportText.itemDetail(nil, correctsElevation: true) == "Elevation not corrected")
        #expect(DEMImportReportText.itemDetail(applied, correctsElevation: false) == nil)
        #expect(DEMImportReportText.summary(records: [applied], correctsElevation: false, commitFailed: false) == nil)
        #expect(DEMImportReportText.summary(records: [applied], correctsElevation: true, commitFailed: true) == nil)
        #expect(
            DEMImportReportText.summary(records: [applied, nil], correctsElevation: true, commitFailed: false) == "DEM elevation for 2 runs: 1 corrected, 1 not corrected after an error."
        )
    }

    // MARK: - Helpers

    private func makeLibraryAppState(
        elevationStore: ((WorkoutLibraryStoreActor) -> any WorkoutElevationCorrecting)? = nil
    ) throws -> (AppState, FileWorkoutLibraryStore, RecordingAccessibilityAnnouncer) {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let store = FileWorkoutLibraryStore(rootURL: library)
        let storeActor = WorkoutLibraryStoreActor(store: store)
        let recorder = RecordingAccessibilityAnnouncer()
        let appState = AppState(
            storeActor: storeActor,
            importService: WorkoutImportService(),
            demSettingsStore: FileDEMTileSettingsStore(rootURL: library),
            elevationStore: elevationStore?(storeActor),
            accessibilityAnnouncer: recorder
        )
        return (appState, store, recorder)
    }

    private func waitForPass(_ appState: AppState) async throws {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if case .finished = appState.elevationCorrection.demCorrectionPassState { return }
            await Task.yield()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        Issue.record("the elevation pass did not finish")
    }

    /// A 3×3 block of 4-pixel Terrarium tiles around (2131, 1450) at zoom 12.
    private func writeTileBlock(height: Float) throws -> URL {
        let folder = root.appendingPathComponent("tiles", isDirectory: true)
        for x in 2_130...2_132 {
            let column = folder.appendingPathComponent("12/\(x)", isDirectory: true)
            try FileManager.default.createDirectory(at: column, withIntermediateDirectories: true)
            for y in 1_449...1_451 {
                try terrariumPNG(height: height).write(to: column.appendingPathComponent("\(y).png"))
            }
        }
        return folder
    }

    /// One tile at zoom 12 far from the route, so a correction finds no
    /// covering tile.
    private func writeTileAwayFromTheRoute() throws -> URL {
        let folder = root.appendingPathComponent("far-tiles", isDirectory: true)
        let column = folder.appendingPathComponent("12/100", isDirectory: true)
        try FileManager.default.createDirectory(at: column, withIntermediateDirectories: true)
        try terrariumPNG(height: 500).write(to: column.appendingPathComponent("100.png"))
        return folder
    }

    private func terrariumPNG(height: Float) throws -> Data {
        let value = Double(height) + 32_768
        let whole = Int(value.rounded(.down))
        let pixel: [UInt8] = [UInt8(whole / 256), UInt8(whole % 256), UInt8((value - Double(whole)) * 256), 255]
        let bytes = Array((0..<16).map { _ in pixel }.joined())
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let buffer = try #require(context.data).bindMemory(to: UInt8.self, capacity: bytes.count)
        for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// A short run inside tile (2131, 1450) with recorded altitude from an
    /// unstated sensor.
    private func writeGPX() throws -> URL {
        var points = ""
        for index in 0..<30 {
            let latitude = 46.4400 + Double(index) * 0.0002
            let time = Date(timeIntervalSince1970: 1_767_225_600 + Double(index) * 8)
            points += "<trkpt lat=\"\(latitude)\" lon=\"7.3000\"><ele>100</ele><time>\(ISO8601DateFormatter().string(from: time))</time></trkpt>\n"
        }
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="RunPlayTest"><trk><name>Run</name><trkseg>
        \(points)</trkseg></trk></gpx>
        """
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("run.gpx")
        try Data(gpx.utf8).write(to: url)
        return url
    }
}

/// Holds each library pass until `releases` ends, and reports no progress, so
/// the pass state changes only when the pass starts and ends.
private nonisolated final class HeldElevationPassStore: WorkoutElevationCorrecting {
    private let store: WorkoutLibraryStoreActor
    private let releases: AsyncStream<Void>

    init(store: WorkoutLibraryStoreActor, releases: AsyncStream<Void>) {
        self.store = store
        self.releases = releases
    }

    func correctElevation(
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector,
        progress: (@Sendable (WorkoutLibraryStoreActor.DEMElevationPassUpdate) -> Void)?
    ) async -> WorkoutLibraryStoreActor.DEMElevationPassResult {
        for await _ in releases {}
        return await store.correctElevation(using: source, corrector: corrector, progress: nil)
    }

    func correctElevation(
        ofWorkout workoutID: UUID,
        using source: any DEMTileSource,
        corrector: DEMElevationCorrector
    ) async throws -> RunWorkout {
        try await store.correctElevation(ofWorkout: workoutID, using: source, corrector: corrector)
    }

    func setUsesRecordedElevation(
        _ usesRecorded: Bool,
        ofWorkout workoutID: UUID,
        source: (any DEMTileSource)?,
        corrector: DEMElevationCorrector
    ) async throws -> RunWorkout {
        try await store.setUsesRecordedElevation(usesRecorded, ofWorkout: workoutID, source: source, corrector: corrector)
    }
}
