import Combine
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest
import RunPlayCore
import RunPlayPlatform
@testable import RunPlayStudio

/// Settings → Elevation: choosing the tile folder, correcting new imports,
/// the library pass, and refreshing what shows elevation. Tiles are real
/// Terrarium PNGs on disk; the route sits in tile (2131, 1450) at zoom 12.
@MainActor
final class AppStateElevationCorrectionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AppStateElevation-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    // MARK: - Folder

    func testChoosingAFolderSavesItOpensItAndArmsImports() throws {
        let tiles = try writeTileBlock(height: 612)
        let settingsStore = FileDEMTileSettingsStore(rootURL: root.appendingPathComponent("library"))
        let appState = AppState(demSettingsStore: settingsStore, accessibilityAnnouncer: RecordingAccessibilityAnnouncer())

        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: tiles))

        XCTAssertEqual(appState.elevationCorrection.demFolderStatus, .ready)
        let folder = try XCTUnwrap(appState.elevationCorrection.demTileSettings.folder)
        XCTAssertEqual(folder.availableZooms, [12])
        XCTAssertEqual(folder.zoom, 12)
        XCTAssertEqual(folder.tileSize, 4)
        XCTAssertEqual(settingsStore.loadOrDefault(), appState.elevationCorrection.demTileSettings, "saved beside the library")
        XCTAssertNotNil(appState.elevationCorrection.demImportCorrection, "new imports are corrected by default")

        appState.elevationCorrection.setDEMCorrectsNewImports(false)
        XCTAssertNil(appState.elevationCorrection.demImportCorrection)
        XCTAssertFalse(settingsStore.loadOrDefault().correctsNewImports)

        appState.elevationCorrection.forgetDEMTileFolder()
        XCTAssertEqual(appState.elevationCorrection.demFolderStatus, .notChosen)
        XCTAssertNil(settingsStore.loadOrDefault().folder)
    }

    func testAFolderWithoutTilesIsRefusedAndAMissingOneIsReported() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        XCTAssertNotNil(appState.elevationCorrection.chooseDEMTileFolder(at: root))
        XCTAssertNil(appState.elevationCorrection.demTileSettings.folder)

        let tiles = try writeTileBlock(height: 5)
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: tiles))
        try FileManager.default.removeItem(at: tiles)
        appState.elevationCorrection.openDEMTileFolder()
        guard case .unavailable = appState.elevationCorrection.demFolderStatus else {
            return XCTFail("a vanished folder is reported, not silently dropped")
        }
        XCTAssertNil(appState.elevationCorrection.demImportCorrection)
    }

    // MARK: - Imports

    func testImportedRunsAreCorrectedBeforeTheyAreSaved() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))

        await appState.imports.importWorkout(from: try writeGPX())

        let workout = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertEqual(workout.demElevationCorrection?.outcome, .applied)
        XCTAssertTrue(workout.routePoints.allSatisfy { $0.demAltitudeMeters == 612 })
        XCTAssertEqual(try store.loadWorkout(id: workout.id).demElevationCorrection?.outcome, .applied)
        XCTAssertEqual(
            recorder.messages.last,
            "Imported run.gpx. Elevation corrected from DEM tiles covering 100% of the route, "
                + "replacing recorded altitude from an unstated sensor."
        )
    }

    func testWatchFolderImportsCarryTheElevationSummaryOnTheirRow() async throws {
        let (appState, _, _) = try makeLibraryAppState()
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))

        let result = await appState.imports.performWatchFolderImport(
            from: try writeGPX(),
            configuration: WatchFolderConfiguration(displayName: "Inbox", bookmarkData: Data())
        )

        XCTAssertEqual(result.outcome, .imported)
        XCTAssertEqual(
            result.detail,
            "Elevation corrected from DEM tiles covering 100% of the route, replacing recorded altitude from an unstated sensor."
        )
        XCTAssertEqual(appState.workouts.first?.demElevationCorrection?.outcome, .applied)
    }

    // MARK: - Library pass

    func testLibraryPassCorrectsEarlierImportsAndRefreshesTheSelectedRun() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let imported = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertNil(imported.demElevationCorrection, "no folder at import time")
        let staleContext = appState.analysisContext(for: imported)
        XCTAssertEqual(staleContext.elevationProfile.sourceCounts.demPointCount, 0)

        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))
        XCTAssertEqual(appState.elevationCorrection.demUncorrectedCount, 1)
        appState.elevationCorrection.correctLibraryElevation()
        try await waitForPass(appState)

        guard case .finished(let summary) = appState.elevationCorrection.demCorrectionPassState else {
            return XCTFail("the pass reports what it did")
        }
        XCTAssertEqual(summary, "Corrected 1 run; 0 runs needed no change.")
        XCTAssertEqual(recorder.messages.last, "Elevation correction finished. Corrected 1 run; 0 runs needed no change.")
        let corrected = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertEqual(corrected.demElevationCorrection?.outcome, .applied)
        let listed = try XCTUnwrap(appState.workouts.first)
        XCTAssertEqual(listed.demElevationCorrection?.coverage, corrected.demElevationCorrection?.coverage)
        XCTAssertEqual(listed.summary, corrected.summary)
        XCTAssertEqual(appState.elevationCorrection.demUncorrectedCount, 0)
        XCTAssertEqual(
            appState.analysisContext(for: corrected).elevationProfile.sourceCounts.demPointCount,
            corrected.routePoints.count,
            "the cached context is rebuilt from DEM elevation"
        )
        XCTAssertEqual(try store.loadWorkout(id: corrected.id).demElevationCorrection?.outcome, .applied)
    }

    func testElevationChangesRefreshTheRecordBadges() throws {
        let appState = AppState(accessibilityAnnouncer: RecordingAccessibilityAnnouncer())
        let revision = appState.personalRecordsLibraryRevision
        appState.applyElevationChanges([RunWorkout(routePoints: [])])
        XCTAssertEqual(appState.personalRecordsLibraryRevision, revision + 1, "biggest ascent may have changed")
        appState.applyElevationChanges([])
        XCTAssertEqual(appState.personalRecordsLibraryRevision, revision + 1, "nothing changed, nothing refreshed")
    }

    /// A library pass that corrects nothing hands `finishElevationPass` an
    /// empty set, so `AppState` publishes nothing: the pass end reaches the
    /// focused Workout-menu commands only if the detail view observes the
    /// elevation model itself.
    func testSkippedPassPublishesOnTheModelTheDetailViewObserves() async throws {
        let (appState, _, _) = try makeLibraryAppState()
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))
        await appState.imports.importWorkout(from: try writeGPX())
        let workout = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertEqual(workout.demElevationCorrection?.outcome, .applied, "corrected at import, so the pass skips it")

        let view = WorkoutDetailView(workout: workout, appState: appState)
        let observed = try XCTUnwrap(
            observedElevationModel(of: view),
            "the detail view observes the model that publishes the elevation pass state"
        )
        XCTAssertTrue(observed === appState.elevationCorrection)

        var publishCount = 0
        let subscription = observed.objectWillChange.sink { _ in publishCount += 1 }
        defer { subscription.cancel() }

        appState.elevationCorrection.correctLibraryElevation()
        XCTAssertFalse(appState.elevationCorrection.canCorrectElevation(of: workout), "Correct Elevation is off while the pass runs")
        let publishesWhileRunning = publishCount
        try await waitForPass(appState)

        guard case .finished(let summary) = appState.elevationCorrection.demCorrectionPassState else {
            return XCTFail("the pass reports what it did")
        }
        XCTAssertEqual(summary, "Corrected 0 runs; 1 run needed no change.")
        XCTAssertTrue(appState.elevationCorrection.canCorrectElevation(of: workout), "Correct Elevation is back on")
        XCTAssertGreaterThan(publishCount, publishesWhileRunning, "the pass end reaches what the detail view observes")
    }

    /// The elevation model `WorkoutDetailView` observes, found by reflection:
    /// `@ObservedObject` wiring is otherwise invisible outside the view.
    private func observedElevationModel(of view: WorkoutDetailView) -> ElevationCorrectionModel? {
        Mirror(reflecting: view).children
            .compactMap { ($0.value as? ObservedObject<ElevationCorrectionModel>)?.wrappedValue }
            .first
    }

    // MARK: - One run

    func testUseRecordedElevationAndCorrectingAgainForOneRun() async throws {
        let (appState, store, recorder) = try makeLibraryAppState()
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))
        await appState.imports.importWorkout(from: try writeGPX())
        let corrected = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertTrue(appState.elevationCorrection.canCorrectElevation(of: corrected))
        XCTAssertFalse(appState.elevationCorrection.usesRecordedElevation(corrected))

        await appState.elevationCorrection.setUsesRecordedElevation(true, for: corrected)

        let recorded = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertTrue(appState.elevationCorrection.usesRecordedElevation(recorded))
        XCTAssertFalse(appState.elevationCorrection.canCorrectElevation(of: recorded), "Correct Elevation is off while recorded is chosen")
        XCTAssertTrue(recorded.routePoints.allSatisfy { $0.demAltitudeMeters == nil })
        XCTAssertEqual(appState.workouts.first?.demElevationCorrection?.outcome, .optedOut)
        XCTAssertEqual(try store.loadWorkout(id: recorded.id).demElevationCorrection?.outcome, .optedOut)
        XCTAssertEqual(recorder.messages.last, "Using recorded elevation for this run.")
        XCTAssertEqual(
            appState.analysisContext(for: recorded).elevationProfile.sourceCounts.demPointCount,
            0,
            "the chart reads recorded altitude again"
        )

        await appState.elevationCorrection.setUsesRecordedElevation(false, for: recorded)
        let again = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertEqual(again.demElevationCorrection?.outcome, .applied, "corrected again while the folder is open")

        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 700)))
        await appState.elevationCorrection.correctElevation(of: again)
        XCTAssertTrue(try XCTUnwrap(appState.selectedWorkout).routePoints.allSatisfy { $0.demAltitudeMeters == 700 })
    }

    /// Workout ▸ Correct Elevation from the Overview tab: the result shows
    /// in the run's detail view, not only in a VoiceOver announcement.
    func testCorrectingOneRunPublishesItsResultForTheDetailView() async throws {
        let (appState, _, recorder) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let run = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileAwayFromTheRoute()))
        XCTAssertTrue(appState.elevationCorrection.canCorrectElevation(of: run))

        await appState.elevationCorrection.correctElevation(of: run)

        let summary = "Elevation not corrected: no DEM tile covers this route."
        XCTAssertEqual(recorder.messages.last, summary, "the announcement is unchanged")
        XCTAssertEqual(
            appState.elevationCorrection.singleRunCorrectionStatus,
            SingleRunElevationStatus(workoutID: run.id, message: summary)
        )
        XCTAssertEqual(appState.elevationCorrection.singleRunCorrectionMessage(for: run.id), summary)
        XCTAssertNil(appState.elevationCorrection.singleRunCorrectionMessage(for: UUID()), "only that run shows it")

        appState.elevationCorrection.dismissSingleRunCorrectionStatus()
        XCTAssertNil(appState.elevationCorrection.singleRunCorrectionMessage(for: run.id))
    }

    /// A library pass that corrects the run again supersedes the one-run
    /// result, so the detail view stops showing it.
    func testLibraryPassThatCorrectsTheRunClearsItsOneRunResult() async throws {
        let (appState, _, _) = try makeLibraryAppState()
        await appState.imports.importWorkout(from: try writeGPX())
        let run = try XCTUnwrap(appState.selectedWorkout)
        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileAwayFromTheRoute()))
        await appState.elevationCorrection.correctElevation(of: run)
        XCTAssertEqual(appState.elevationCorrection.singleRunCorrectionStatus?.workoutID, run.id)

        XCTAssertNil(appState.elevationCorrection.chooseDEMTileFolder(at: try writeTileBlock(height: 612)))
        appState.elevationCorrection.correctLibraryElevation()
        try await waitForPass(appState)

        XCTAssertEqual(appState.workouts.first?.demElevationCorrection?.outcome, .applied, "the pass changed this run")
        XCTAssertNil(appState.elevationCorrection.singleRunCorrectionStatus)
    }

    func testCachedContextNeverOutlivesAnElevationChange() throws {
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
        XCTAssertNotNil(appState.cachedAnalysisContext(for: recorded))

        var corrected = recorded
        for index in corrected.routePoints.indices { corrected.routePoints[index].demAltitudeMeters = 300 }
        corrected.demElevationCorrection = DEMElevationCorrection(
            outcome: .applied,
            tileSet: DEMTileSetIdentity(folderID: UUID(), zoom: 12, tileSize: 4),
            correctedAt: Date()
        )
        XCTAssertNil(appState.cachedAnalysisContext(for: corrected), "same point IDs, different elevation")
    }

    // MARK: - Report wording

    func testReportTextNamesCoverageOnlyWhenTheImportCorrected() {
        var coverage = DEMElevationCoverage()
        coverage.pointCount = 10
        coverage.sampledPointCount = 9
        coverage.missingTilePointCount = 1
        let applied = DEMElevationCorrection(outcome: .applied, tileSet: nil, correctedAt: Date(), coverage: coverage)

        XCTAssertEqual(DEMImportReportText.itemDetail(applied, correctsElevation: true), "DEM tiles cover 90%")
        XCTAssertEqual(DEMImportReportText.itemDetail(nil, correctsElevation: true), "Elevation not corrected")
        XCTAssertNil(DEMImportReportText.itemDetail(applied, correctsElevation: false))
        XCTAssertNil(DEMImportReportText.summary(records: [applied], correctsElevation: false, commitFailed: false))
        XCTAssertNil(DEMImportReportText.summary(records: [applied], correctsElevation: true, commitFailed: true))
        XCTAssertEqual(
            DEMImportReportText.summary(records: [applied, nil], correctsElevation: true, commitFailed: false),
            "DEM elevation for 2 runs: 1 corrected, 1 not corrected after an error."
        )
    }

    // MARK: - Helpers

    private func makeLibraryAppState() throws -> (AppState, FileWorkoutLibraryStore, RecordingAccessibilityAnnouncer) {
        let library = root.appendingPathComponent("library", isDirectory: true)
        let store = FileWorkoutLibraryStore(rootURL: library)
        let recorder = RecordingAccessibilityAnnouncer()
        let appState = AppState(
            storeActor: WorkoutLibraryStoreActor(store: store),
            importService: WorkoutImportService(),
            demSettingsStore: FileDEMTileSettingsStore(rootURL: library),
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
        XCTFail("the elevation pass did not finish")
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
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let buffer = try XCTUnwrap(context.data).bindMemory(to: UInt8.self, capacity: bytes.count)
        for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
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
