import AVFoundation
import Foundation
import Testing
import Synchronization
import CoreTransferable
import UniformTypeIdentifiers
@testable import RunPlayStudio
@testable import RunPlayCore

#if DEBUG
// The synthetic map preparer injected throughout this suite is compiled
// only in DEBUG builds; guard the file so CI's release-mode test build still
// compiles.
@Suite struct WorkoutVideoExportViewModelTests {
    @Test func testInitialConfigurationAndFilename() {
        let workout = sampleWorkout()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .dark,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: SyntheticWorkoutVideoMapPreparer()),
            announcementPolicy: .silent()
        )
        #expect(vm.configuration.duration == .thirtySeconds)
        #expect(vm.configuration.appearance == .dark)
        #expect(vm.defaultFilename().hasSuffix("-replay.mp4"))
    }

    @Test func testDurationChangeDoesNotDropCachedMapAfterPrepare() async throws {
        let exporter = WorkoutVideoExporter(mapPreparer: CountingVideoMapPreparer())
        let counting = exporter
        _ = counting

        let preparer = CountingVideoMapPreparer()
        let smallPolicy = WorkoutVideoExportPolicy(
            width: 320,
            height: 180,
            framesPerSecond: 10,
            averageBitRate: 400_000,
            maximumFrameCount: 900
        )
        let posterPolicy = WorkoutVideoExportPolicy(
            width: 160,
            height: 90,
            framesPerSecond: 10,
            averageBitRate: 200_000,
            maximumFrameCount: 900
        )
        let vm = WorkoutVideoExportViewModel(
            workout: sampleWorkout(),
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: smallPolicy,
            posterPolicy: posterPolicy
        )

        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.posterImage != nil, "Poster should be ready before duration change")
        let preparesAfterFirst = preparer.prepareCount
        #expect(preparesAfterFirst >= 1)

        var updated = vm.configuration
        updated.duration = .fifteenSeconds
        vm.configuration = updated
        await vm.previewTask?.value
        #expect(preparer.prepareCount == preparesAfterFirst)
        #expect(vm.posterImage != nil)
    }

    @Test func testDurationChangeReusesMapPreparationAlreadyInFlight() async throws {
        let preparer = GatedCountingVideoMapPreparer()
        let workout = sampleWorkout()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .thirtySeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            analysisContext: WorkoutAnalysisContext(workout: workout),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 600
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 600
            )
        )

        vm.onAppear()
        await preparer.waitUntilStarted()
        #expect(preparer.prepareCount == 1)

        var updated = vm.configuration
        updated.duration = .fifteenSeconds
        vm.configuration = updated
        let preview = vm.previewTask
        for _ in 0..<20 { await Task.yield() }
        #expect(preparer.prepareCount == 1)

        await preparer.release()
        await preview?.value
        #expect(vm.canExport)
        #expect(preparer.prepareCount == 1)
        #expect(vm.configuration.duration == .fifteenSeconds)
    }

    @Test func testAppearanceChangeRequestsNewMap() async throws {
        let preparer = CountingVideoMapPreparer()
        let vm = WorkoutVideoExportViewModel(
            workout: sampleWorkout(),
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            )
        )
        vm.onAppear()
        await vm.previewTask?.value
        let first = preparer.prepareCount
        var updated = vm.configuration
        updated.appearance = .dark
        vm.configuration = updated
        await vm.previewTask?.value
        #expect(preparer.prepareCount > first)
    }

    @Test func testExportWithTheRealExporterWritesATemporaryFileUntilItIsSaved() async throws {
        let workout = sampleWorkout()
        let preparer = SyntheticWorkoutVideoMapPreparer()
        let vm = WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            exporter: WorkoutVideoExporter(mapPreparer: preparer),
            announcementPolicy: .silent(),
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            )
        )
        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.posterImage != nil)

        await vm.export()

        let encoded = try #require(vm.encodedVideoURL)
        #expect(vm.phase == .awaitingDestination)
        #expect(!vm.isExporting)
        #expect(vm.lastExportedFilename == nil)
        #expect(try Data(contentsOf: encoded).isEmpty == false)

        vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Chosen.mp4")))
        #expect(vm.phase == .completed)
        #expect(vm.lastExportedFilename == "Chosen.mp4")
        #expect(vm.encodedVideoURL == nil)
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
    }

    @Test func testExportFailureCanRetryAndCompletionProgressCannotRaceFilename() async throws {
        let attempts = AttemptCounter()
        let recorder = RecordingAccessibilityAnnouncer()
        let client = TestVideoExportClient { url, progress in
            let attempt = await attempts.next()
            if attempt == 1 {
                throw WorkoutVideoExportError.finalizationFailed(
                    "/private/tmp/runplay-video-secret.mp4"
                )
            }
            // A client that reports completion before returning must not make
            // the sheet observe completion before the result filename exists.
            await progress(WorkoutVideoExportProgress(
                phase: .completed,
                completedFrames: 150,
                totalFrames: 150
            ))
            return Self.fakeResult(url: url)
        }
        let vm = makeViewModel(
            workout: sampleWorkout(),
            exporter: client,
            announcementPolicy: AccessibilityAnnouncementPolicy(announcer: recorder)
        )
        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.canExport)

        await vm.export()
        #expect(vm.phase == .failed)
        #expect(vm.encodedVideoURL == nil, "a failed encode offers nothing to save or share")
        #expect(vm.canExport)
        #expect(!(vm.errorMessage?.contains("/private/tmp") ?? true))

        await vm.export()
        #expect(vm.phase == .awaitingDestination)
        #expect(vm.lastExportedFilename == nil)
        #expect(!vm.canExport, "the encoded video is waiting to be saved or shared")
        #expect(recorder.messages.contains("Video ready to save or share."))

        vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Retry.mp4")))
        #expect(vm.phase == .completed)
        #expect(vm.lastExportedFilename == "Retry.mp4")
        #expect(
            recorder.messages.filter { $0.hasPrefix("Video exported ") }.count == 1
        )
    }

    @Test func testCancellationStaysBusyUntilExporterCleanupAcknowledges() async throws {
        let gate = ExportCleanupGate()
        let cancellationGate = TestCancellationGate()
        let folder = Mutex<URL?>(nil)
        let client = TestVideoExportClient { url, progress in
            folder.withLock { $0 = url.deletingLastPathComponent() }
            try Data("partial".utf8).write(to: url)
            await progress(WorkoutVideoExportProgress(
                phase: .encoding,
                completedFrames: 1,
                totalFrames: 150
            ))
            await gate.markStarted()
            do {
                try await cancellationGate.suspendUntilCancelled()
            } catch {
                // Hold the task until deterministic cleanup is released.
            }
            await gate.waitForCleanupRelease()
            throw WorkoutVideoExportError.cancelled
        }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client)
        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.canExport)

        let export = Task { await vm.export() }
        await gate.waitUntilStarted()
        vm.cancelExport()

        #expect(vm.isExporting)
        #expect(vm.isCancelling)
        #expect(!vm.canExport)
        #expect(vm.phase == .cancelling)

        await gate.releaseCleanup()
        await export.value
        #expect(!vm.isExporting)
        #expect(!vm.isCancelling)
        #expect(vm.phase == .cancelled)
        #expect(vm.encodedVideoURL == nil, "a cancelled encode offers nothing to save or share")
        #expect(vm.canExport)
        let encodeFolder = try #require(folder.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: encodeFolder.path))
    }

    @Test func testFailedEncodeRemovesItsTemporaryFile() async throws {
        let folder = Mutex<URL?>(nil)
        let vm = makeViewModel(workout: sampleWorkout(), exporter: TestVideoExportClient { url, _ in
            folder.withLock { $0 = url.deletingLastPathComponent() }
            try Data("partial".utf8).write(to: url)
            throw WorkoutVideoExportError.finalizationFailed("disk full")
        })
        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.canExport)

        await vm.export()

        #expect(vm.phase == .failed)
        #expect(vm.encodedVideoURL == nil)
        let encodeFolder = try #require(folder.withLock { $0 })
        #expect(!FileManager.default.fileExists(atPath: encodeFolder.path))
    }

    /// How a finished video that was never shared stops being needed.
    enum UnsharedOutcome: CaseIterable {
        case saved, sheetClosed, optionsChanged
    }

    private func end(_ vm: WorkoutVideoExportViewModel, _ outcome: UnsharedOutcome) {
        switch outcome {
        case .saved: vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Chosen.mp4")))
        case .sheetClosed: vm.dismissCleanup()
        case .optionsChanged: vm.configuration.duration = .sixtySeconds
        }
    }

    @Test(arguments: UnsharedOutcome.allCases)
    func testUnsharedVideoIsRemovedAtOnce(outcome: UnsharedOutcome) async throws {
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient)
        let encoded = try await finishedVideo(of: vm)

        end(vm, outcome)

        #expect(vm.encodedVideoURL == nil)
        #expect(vm.sharedVideo == nil)
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
        #expect(vm.errorMessage == nil)
        #expect((vm.lastExportedFilename != nil) == (outcome == .saved))
    }

    /// The sheet plays the finished video. However the video ends, the player
    /// stops and lets go of the file while the file is still there.
    @Test(arguments: UnsharedOutcome.allCases)
    func testThePlayerIsReleasedBeforeTheVideoIsRemoved(outcome: UnsharedOutcome) async throws {
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient)
        #expect(vm.player == nil)
        let encoded = try await finishedVideo(of: vm)
        let player = try #require(vm.player)
        #expect((player.currentItem?.asset as? AVURLAsset)?.url == encoded)
        #expect(player.rate == 0, "the video does not start by itself")
        let fileWasThere = Mutex<Bool?>(nil)
        let release = player.observe(\.currentItem) { player, _ in
            guard player.currentItem == nil else { return }
            fileWasThere.withLock { $0 = FileManager.default.fileExists(atPath: encoded.path) }
        }
        defer { release.invalidate() }
        player.play()

        end(vm, outcome)

        #expect(vm.player == nil)
        #expect(player.rate == 0)
        #expect(player.currentItem == nil)
        #expect(fileWasThere.withLock { $0 } == true)
        #expect(!FileManager.default.fileExists(atPath: encoded.path))
    }

    /// `VideoPlayer` aborts the app when the app does not link AVKit itself.
    @Test func testTheAppLinksThePlayersFramework() {
        #expect(NSClassFromString("AVPlayerView") != nil)
    }

    @Test func testFailedSaveKeepsTheVideoUntilTheSheetCloses() async throws {
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient)
        let encoded = try await finishedVideo(of: vm)

        vm.finishSaving(.failure(CocoaError(.fileWriteOutOfSpace)))

        #expect(vm.errorMessage != nil)
        #expect(vm.lastExportedFilename == nil)
        #expect(vm.phase == .awaitingDestination)
        #expect(vm.encodedVideoURL == encoded, "the video can be saved again")
        // "Try Again…" then saves; it does not export.
        #expect(vm.canSave)
        #expect(!vm.canExport)
        #expect(vm.player?.currentItem != nil, "the video can still be played")
        #expect(vm.sharedVideo != nil)
        #expect(FileManager.default.fileExists(atPath: encoded.path))

        vm.dismissCleanup()

        #expect(vm.encodedVideoURL == nil)
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
    }

    /// `ShareLink` exports the item through the same Transferable call.
    @Test func testSharingExportsTheFileThatSavingWouldWrite() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient, temporaryRoot: root)
        let encoded = try await finishedVideo(of: vm)
        let shared = try #require(vm.sharedVideo)

        #expect(shared.suggestedFilename == vm.defaultFilename())
        #expect(shared.exportedContentTypes() == [.mpeg4Movie])
        let received = root.appendingPathComponent("received", isDirectory: true)
        try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
        let copy = try await shared.export(to: received, contentType: .mpeg4Movie)

        #expect(copy.lastPathComponent == vm.defaultFilename())
        #expect(try Data(contentsOf: copy) == Data(contentsOf: encoded))
    }

    /// How the sheet ends after the share menu took the video.
    enum SharedOutcome: CaseIterable {
        case saved, sheetClosed, optionsChanged
    }

    @Test(arguments: SharedOutcome.allCases)
    func testSharedVideoStaysReadableUntilItIsStale(outcome: SharedOutcome) async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient, temporaryRoot: root)
        let encoded = try await finishedVideo(of: vm)
        let shared = try #require(vm.sharedVideo)
        // The share menu asks for the file when it opens.
        _ = try await shared.exported(as: .mpeg4Movie)
        #expect(shared.video.wasOfferedForSharing)

        switch outcome {
        case .saved: vm.finishSaving(.success(URL(fileURLWithPath: "/Movies/Chosen.mp4")))
        case .sheetClosed: vm.dismissCleanup()
        case .optionsChanged: vm.configuration.duration = .sixtySeconds
        }

        #expect(vm.encodedVideoURL == nil, "the sheet has finished with the video")
        #expect(try Data(contentsOf: encoded) == Data("video".utf8), "the receiving app can still read it")

        let lifetime = TemporaryReplayVideo.sharedLifetime
        TemporaryReplayVideo.removeStale(in: root, now: Date().addingTimeInterval(lifetime - 60))
        #expect(FileManager.default.fileExists(atPath: encoded.path))
        TemporaryReplayVideo.removeStale(in: root, now: Date().addingTimeInterval(lifetime + 60))
        #expect(!FileManager.default.fileExists(atPath: encoded.deletingLastPathComponent().path))
    }

    @Test func testOfferingAnOldVideoStartsItsLifetimeAgain() throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = TemporaryReplayVideo.newFolder(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let video = TemporaryReplayVideo(url: folder.appendingPathComponent("run-replay.mp4"))
        try Data("video".utf8).write(to: video.url)
        let lifetime = TemporaryReplayVideo.sharedLifetime
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * lifetime)],
            ofItemAtPath: folder.path
        )

        video.markOfferedForSharing()
        TemporaryReplayVideo.removeStale(in: root)

        #expect(FileManager.default.fileExists(atPath: video.url.path))
    }

    @Test func testStaleRemovalTakesOnlyOldVideoFolders() throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileManager = FileManager.default
        let old = Date().addingTimeInterval(-2 * TemporaryReplayVideo.sharedLifetime)
        let staleVideo = TemporaryReplayVideo.newFolder(in: root)
        let freshVideo = TemporaryReplayVideo.newFolder(in: root)
        let otherFolder = root.appendingPathComponent("AnotherApp-Video", isDirectory: true)
        for folder in [staleVideo, freshVideo, otherFolder] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("video".utf8).write(to: folder.appendingPathComponent("run-replay.mp4"))
        }
        for folder in [staleVideo, otherFolder] {
            try fileManager.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        }

        TemporaryReplayVideo.removeStale(in: root)

        #expect(!fileManager.fileExists(atPath: staleVideo.path))
        #expect(fileManager.fileExists(atPath: freshVideo.path))
        #expect(fileManager.fileExists(atPath: otherFolder.path))
    }

    // MARK: - App Nap, sleep and the notice

    /// The activity that keeps App Nap and idle sleep away is held while the
    /// exporter runs, and released when the encode ends, however it ends.
    @Test(arguments: [ExportEnding.finished, .failed, .cancelled])
    func testTheExportActivityIsHeldDuringTheEncodeAndAlwaysReleased(ending: ExportEnding) async throws {
        let system = RecordingVideoExportSystem()
        let heldDuringEncode = Mutex<Int?>(nil)
        let client = TestVideoExportClient { url, _ in
            heldDuringEncode.withLock { $0 = system.heldActivityCount }
            switch ending {
            case .finished: return Self.fakeResult(url: url)
            case .failed: throw WorkoutVideoExportError.finalizationFailed("disk full")
            case .cancelled: throw WorkoutVideoExportError.cancelled
            }
        }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client, system: system)
        vm.onAppear()
        await vm.previewTask?.value
        #expect(system.heldActivityCount == 0, "the preview needs no activity")

        await vm.export()

        #expect(heldDuringEncode.withLock { $0 } == 1)
        #expect(system.heldActivityCount == 0)
        #expect(system.begunActivityCount == 1)
    }

    @Test func testTheUserIsAskedAboutNotificationsWhenAnExportStartsAndNotBefore() async throws {
        let system = RecordingVideoExportSystem()
        let vm = makeViewModel(workout: sampleWorkout(), exporter: TestVideoExportClient.succeeding, system: system)
        vm.onAppear()
        await vm.previewTask?.value
        #expect(system.permissionRequestCount == 0, "opening the sheet asks nothing")

        await vm.export()

        #expect(system.permissionRequestCount == 1)
    }

    @Test func testAFinishedExportBehindAnotherAppPostsANotice() async throws {
        let system = RecordingVideoExportSystem(isAppActive: false)
        let workout = sampleWorkout()
        let vm = makeViewModel(workout: workout, exporter: TestVideoExportClient.succeeding, system: system)
        vm.onAppear()
        await vm.previewTask?.value

        await vm.export()

        #expect(system.notices == [.finished(workoutName: workout.displayName)])
        #expect(vm.phase == .awaitingDestination)
    }

    @Test func testAFailedExportBehindAnotherAppPostsANoticeWithoutAPath() async throws {
        let system = RecordingVideoExportSystem(isAppActive: false)
        let workout = sampleWorkout()
        let client = TestVideoExportClient { _, _ in
            throw WorkoutVideoExportError.finalizationFailed("/private/tmp/runplay-video-secret.mp4")
        }
        let vm = makeViewModel(workout: workout, exporter: client, system: system)
        vm.onAppear()
        await vm.previewTask?.value

        await vm.export()

        let notice = try #require(system.notices.first)
        guard case .failed(let name, let message) = notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(name == workout.displayName)
        #expect(message == vm.errorMessage)
        #expect(!notice.body.contains("/private/tmp"))
        #expect(system.notices.count == 1)
    }

    /// In this app the sheet shows the result, and a cancelled export is the
    /// user's own act: neither posts a notice.
    @Test func testNoNoticeInTheFrontAppOrAfterCancelling() async throws {
        let front = RecordingVideoExportSystem(isAppActive: true)
        let frontVM = makeViewModel(workout: sampleWorkout(), exporter: TestVideoExportClient.succeeding, system: front)
        frontVM.onAppear()
        await frontVM.previewTask?.value
        await frontVM.export()
        #expect(front.notices.isEmpty)

        let behind = RecordingVideoExportSystem(isAppActive: false)
        let cancelling = TestVideoExportClient { _, _ in throw WorkoutVideoExportError.cancelled }
        let behindVM = makeViewModel(workout: sampleWorkout(), exporter: cancelling, system: behind)
        behindVM.onAppear()
        await behindVM.previewTask?.value
        await behindVM.export()
        #expect(behindVM.phase == .cancelled)
        #expect(behind.notices.isEmpty)
    }

    /// The system can take long to post the notice. Meanwhile the Mac may
    /// sleep, and the user can come back, share the video and close the sheet:
    /// the end of the export must not delete the shared video.
    @Test func testTheEncodeIsOverBeforeTheNoticeIsPosted() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = RecordingVideoExportSystem(isAppActive: false)
        let vm = makeViewModel(workout: sampleWorkout(), exporter: Self.writingClient, temporaryRoot: root, system: system)
        var heldWhilePosting: Int?
        var sharedURL: URL?
        system.whilePosting = {
            heldWhilePosting = system.heldActivityCount
            sharedURL = vm.encodedVideoURL
            _ = try? await vm.sharedVideo?.exported(as: .mpeg4Movie)
            vm.dismissCleanup()
        }
        vm.onAppear()
        await vm.previewTask?.value

        await vm.export()

        #expect(heldWhilePosting == 0)
        let url = try #require(sharedURL)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func testAFailedExportReleasesTheActivityBeforeTheNotice() async throws {
        let system = RecordingVideoExportSystem(isAppActive: false)
        let client = TestVideoExportClient { _, _ in throw WorkoutVideoExportError.finalizationFailed("disk full") }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client, system: system)
        var heldWhilePosting: Int?
        system.whilePosting = { heldWhilePosting = system.heldActivityCount }
        vm.onAppear()
        await vm.previewTask?.value

        await vm.export()

        #expect(heldWhilePosting == 0)
    }

    @Test func testNoticeTextNamesTheRun() {
        let finished = VideoExportNotice.finished(workoutName: "Morning Run")
        let failed = VideoExportNotice.failed(workoutName: "Morning Run", message: "The disk is full.")

        #expect(finished.title == "Route replay video is ready")
        #expect(finished.body == "Morning Run: open RunPlay Studio to save or share it.")
        #expect(failed.title == "Route replay export failed")
        #expect(failed.body == "Morning Run: The disk is full.")
    }

    @Test func testUnavailableInitialRouteColorNormalizesToSolidTruthfully() async throws {
        let sparse = sampleWorkout(includeHeartRate: false)
        let vm = WorkoutVideoExportViewModel(
            workout: sparse,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .heartRate
            ),
            analysisContext: WorkoutAnalysisContext(workout: sparse),
            exporter: TestVideoExportClient.succeeding,
            announcementPolicy: .silent()
        )
        vm.onAppear()
        await vm.updateAvailabilityProbe()
        await vm.previewTask?.value

        #expect(vm.configuration.routeColorMode == .solid)
        #expect(vm.posterAccessibilityLabel.contains("Solid route color"))
        #expect(!vm.isModeAvailable(.heartRate))
    }

    @Test func testPosterFailureCanRetry() async throws {
        let client = TestVideoExportClient(posterFailuresBeforeSuccess: 1) { url, _ in
            Self.fakeResult(url: url)
        }
        let vm = makeViewModel(workout: sampleWorkout(), exporter: client)

        vm.onAppear()
        await vm.previewTask?.value

        #expect(vm.phase == .failed)
        #expect(vm.posterImage == nil)
        #expect(!vm.canExport)

        vm.retryPreview()
        await vm.previewTask?.value

        #expect(vm.phase == .awaitingDestination)
        #expect(vm.posterImage != nil)
        #expect(vm.errorMessage == nil)
        #expect(!vm.isPreviewFailure)
    }

    // MARK: - Helpers

    private func sampleWorkout(includeHeartRate: Bool = true) -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<25 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 4),
                    latitude: 37.77 + index * 0.0001,
                    longitude: -122.42 + index * 0.00008,
                    altitudeMeters: 12 + index,
                    distanceFromStartMeters: index * 12,
                    elapsedSeconds: index * 4,
                    paceSecondsPerKilometer: 300,
                    heartRateBPM: includeHeartRate ? 138 : nil
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "VM Video", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(totalDistanceMeters: 288, totalElapsedSeconds: 96)
        )
    }

    /// Writes a small file where the encoder would write the video.
    private static let writingClient = TestVideoExportClient { url, _ in
        try Data("video".utf8).write(to: url)
        return fakeResult(url: url)
    }

    private static func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoExportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Runs the preview and the export, and returns the finished video.
    private func finishedVideo(of vm: WorkoutVideoExportViewModel) async throws -> URL {
        vm.onAppear()
        await vm.previewTask?.value
        #expect(vm.canExport)
        await vm.export()
        let encoded = try #require(vm.encodedVideoURL)
        #expect(FileManager.default.fileExists(atPath: encoded.path))
        return encoded
    }

    private func makeViewModel(
        workout: RunWorkout,
        exporter: any WorkoutVideoExportClient,
        announcementPolicy: AccessibilityAnnouncementPolicy = .silent(),
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        system: any VideoExportSystemSupport = NoVideoExportSystemSupport()
    ) -> WorkoutVideoExportViewModel {
        WorkoutVideoExportViewModel(
            workout: workout,
            initialConfiguration: WorkoutVideoExportConfiguration(
                duration: .fifteenSeconds,
                appearance: .light,
                routeColorMode: .solid
            ),
            analysisContext: WorkoutAnalysisContext(workout: workout),
            exporter: exporter,
            announcementPolicy: announcementPolicy,
            policy: WorkoutVideoExportPolicy(
                width: 320,
                height: 180,
                framesPerSecond: 10,
                averageBitRate: 400_000,
                maximumFrameCount: 200
            ),
            posterPolicy: WorkoutVideoExportPolicy(
                width: 160,
                height: 90,
                framesPerSecond: 10,
                averageBitRate: 200_000,
                maximumFrameCount: 200
            ),
            temporaryRoot: temporaryRoot,
            system: system
        )
    }

    nonisolated private static func fakeResult(url: URL) -> WorkoutVideoExportResult {
        WorkoutVideoExportResult(
            url: url,
            filename: url.lastPathComponent,
            fileSizeBytes: 1,
            outputDurationSeconds: 15,
            frameCount: 150,
            width: 320,
            height: 180,
            framesPerSecond: 10
        )
    }
}

enum ExportEnding: Sendable {
    case finished, failed, cancelled
}

/// Records what an export asks of the system, and asks the system nothing.
@MainActor
private final class RecordingVideoExportSystem: VideoExportSystemSupport {
    private let held = Mutex<Set<ObjectIdentifier>>([])
    private(set) var begunActivityCount = 0
    private(set) var permissionRequestCount = 0
    private(set) var notices: [VideoExportNotice] = []
    let isAppActive: Bool
    /// What happens in the app while the system takes its time over a notice.
    var whilePosting: () async -> Void = {}

    init(isAppActive: Bool = true) {
        self.isAppActive = isAppActive
    }

    /// Read from the exporter's own task, so it is not main-actor state.
    nonisolated var heldActivityCount: Int {
        held.withLock { $0.count }
    }

    func beginExportActivity() -> any NSObjectProtocol {
        let token = NSObject()
        begunActivityCount += 1
        held.withLock { _ = $0.insert(ObjectIdentifier(token)) }
        return token
    }

    func endExportActivity(_ token: any NSObjectProtocol) {
        held.withLock { _ = $0.remove(ObjectIdentifier(token)) }
    }

    func askForNotificationPermissionOnce() {
        permissionRequestCount += 1
    }

    func post(_ notice: VideoExportNotice) async {
        notices.append(notice)
        await whilePosting()
    }
}

/// Counts map preparation calls for duration-vs-appearance tests.
private nonisolated final class CountingVideoMapPreparer: WorkoutVideoMapPreparing, Sendable {
    private let countBox = Mutex(0)
    private let base = SyntheticWorkoutVideoMapPreparer()

    var prepareCount: Int {
        countBox.withLock { $0 }
    }

    func prepare(
        request: WorkoutVideoMapPreparationRequest
    ) async throws -> WorkoutVideoMapPreparation {
        countBox.withLock { $0 += 1 }
        return try await base.prepare(request: request)
    }
}

private nonisolated final class GatedCountingVideoMapPreparer: WorkoutVideoMapPreparing, Sendable {
    private let countBox = Mutex(0)
    private let gate = MapPreparationGate()
    private let base = SyntheticWorkoutVideoMapPreparer()

    var prepareCount: Int {
        countBox.withLock { $0 }
    }

    func prepare(
        request: WorkoutVideoMapPreparationRequest
    ) async throws -> WorkoutVideoMapPreparation {
        countBox.withLock { $0 += 1 }
        await gate.markStarted()
        await gate.waitForRelease()
        try Task.checkCancellation()
        return try await base.prepare(request: request)
    }

    func waitUntilStarted() async {
        await gate.waitUntilStarted()
    }

    func release() async {
        await gate.release()
    }
}

private actor MapPreparationGate {
    private let startedStream: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let releaseStream: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation
    private var started = false
    private var released = false

    init() {
        let startedPair = AsyncStream<Void>.makeStream()
        startedStream = startedPair.stream
        startedContinuation = startedPair.continuation
        let releasePair = AsyncStream<Void>.makeStream()
        releaseStream = releasePair.stream
        releaseContinuation = releasePair.continuation
    }

    func markStarted() {
        guard !started else { return }
        started = true
        startedContinuation.yield()
    }

    func waitUntilStarted() async {
        guard !started else { return }
        var iterator = startedStream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func waitForRelease() async {
        guard !released else { return }
        var iterator = releaseStream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func release() {
        guard !released else { return }
        released = true
        releaseContinuation.finish()
    }
}

private nonisolated struct TestVideoExportClient: WorkoutVideoExportClient, Sendable {
    typealias ExportOperation = @Sendable (
        URL,
        @Sendable @concurrent (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult

    private let base = WorkoutVideoExporter(
        mapPreparer: SyntheticWorkoutVideoMapPreparer()
    )
    private let posterFailureCounter: PosterFailureCounter
    private let operation: ExportOperation

    init(
        posterFailuresBeforeSuccess: Int = 0,
        operation: @escaping ExportOperation
    ) {
        self.posterFailureCounter = PosterFailureCounter(
            failuresRemaining: posterFailuresBeforeSuccess
        )
        self.operation = operation
    }

    static let succeeding = TestVideoExportClient { url, _ in
        WorkoutVideoExportResult(
            url: url,
            filename: url.lastPathComponent,
            fileSizeBytes: 1,
            outputDurationSeconds: 15,
            frameCount: 150,
            width: 320,
            height: 180,
            framesPerSecond: 10
        )
    }

    func prepareMap(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?,
        profileProbe: RouteMetricProfileProbe?
    ) async throws -> WorkoutVideoMapPreparation {
        try await base.prepareMap(
            workout: workout,
            configuration: configuration,
            policy: policy,
            analysisContext: analysisContext,
            profileProbe: profileProbe
        )
    }

    func renderPosterResult(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        mapPreparation: WorkoutVideoMapPreparation,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?
    ) throws -> WorkoutVideoPoster {
        if posterFailureCounter.consumeFailure() {
            throw WorkoutVideoExportError.frameRenderingFailed("Poster test failure")
        }
        return try base.renderPosterResult(
            workout: workout,
            configuration: configuration,
            mapPreparation: mapPreparation,
            policy: policy,
            analysisContext: analysisContext
        )
    }

    func export(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        destinationURL: URL,
        policy: WorkoutVideoExportPolicy,
        mapPreparation: WorkoutVideoMapPreparation?,
        analysisContext: WorkoutAnalysisContext?,
        progress: @Sendable @concurrent (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult {
        try await operation(destinationURL, progress)
    }
}

private nonisolated final class PosterFailureCounter: Sendable {
    private let state: Mutex<Int>

    init(failuresRemaining: Int) {
        state = Mutex(failuresRemaining)
    }

    func consumeFailure() -> Bool {
        state.withLock { remaining in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }
}

private actor AttemptCounter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}

private actor ExportCleanupGate {
    private let startedStream: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private var cleanupWaiter: CheckedContinuation<Void, Never>?
    private var started = false
    private var released = false

    init() {
        let startedPair = AsyncStream<Void>.makeStream()
        startedStream = startedPair.stream
        startedContinuation = startedPair.continuation
    }

    func markStarted() {
        guard !started else { return }
        started = true
        startedContinuation.yield()
    }

    func waitUntilStarted() async {
        guard !started else { return }
        var iterator = startedStream.makeAsyncIterator()
        _ = await iterator.next()
    }

    /// Ignores cancellation, unlike a stream: the export task is already
    /// cancelled when it gets here.
    func waitForCleanupRelease() async {
        guard !released else { return }
        await withCheckedContinuation { cleanupWaiter = $0 }
    }

    func releaseCleanup() {
        guard !released else { return }
        released = true
        cleanupWaiter?.resume()
        cleanupWaiter = nil
    }
}
#endif
