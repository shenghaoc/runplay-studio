import AVFoundation
import CoreGraphics
import Foundation
import Observation
import RunPlayCore

nonisolated protocol WorkoutVideoExportClient: Sendable {
    func prepareMap(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?,
        profileProbe: RouteMetricProfileProbe?
    ) async throws -> WorkoutVideoMapPreparation

    func renderPosterResult(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        mapPreparation: WorkoutVideoMapPreparation,
        policy: WorkoutVideoExportPolicy,
        analysisContext: WorkoutAnalysisContext?
    ) throws -> WorkoutVideoPoster

    func export(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        destinationURL: URL,
        policy: WorkoutVideoExportPolicy,
        mapPreparation: WorkoutVideoMapPreparation?,
        analysisContext: WorkoutAnalysisContext?,
        progress: @Sendable @concurrent (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult
}

extension WorkoutVideoExporter: WorkoutVideoExportClient {}

/// Owns video-export configuration, poster preview, and offline encode workflow.
@Observable
final class WorkoutVideoExportViewModel: Identifiable {
    let id = UUID()

    var configuration: WorkoutVideoExportConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            handleConfigurationChange(from: oldValue)
        }
    }

    private(set) var phase: WorkoutVideoExportPhase = .idle
    private(set) var progress = WorkoutVideoExportProgress(phase: .idle)
    private(set) var posterImage: CGImage?
    private(set) var posterAccessibilityLabel: String
    private(set) var errorMessage: String?
    private(set) var mapFailureMessage: String?
    private(set) var availability = RouteMetricModeAvailability(
        pace: false,
        heartRate: false,
        correctedElevation: false
    )
    private(set) var isLoadingAvailability = true
    private(set) var isPreparingPoster = false
    private(set) var isExporting = false
    private(set) var isCancelling = false
    private(set) var isPreviewFailure = false
    private(set) var lastExportedFilename: String?
    /// The finished video in its own temporary folder, while the user saves
    /// or shares it.
    private(set) var encodedVideo: TemporaryReplayVideo?
    /// Plays `encodedVideo` in the sheet, for as long as there is one.
    private(set) var player: AVPlayer?

    private let workout: RunWorkout
    private let exporter: any WorkoutVideoExportClient
    private let announcementPolicy: AccessibilityAnnouncementPolicy
    private let policy: WorkoutVideoExportPolicy
    private let posterPolicy: WorkoutVideoExportPolicy
    private let temporaryRoot: URL
    private let system: any VideoExportSystemSupport

    private var analysisContext: WorkoutAnalysisContext?
    @ObservationIgnored
    var analysisContextTask: Task<WorkoutAnalysisContext, Never>?
    private var profileProbe: RouteMetricProfileProbe?
    @ObservationIgnored
    var profileProbeTask: Task<RouteMetricProfileProbe, Error>?
    private var mapPreparation: WorkoutVideoMapPreparation?
    @ObservationIgnored
    var mapPreparationTask: Task<WorkoutVideoMapPreparation, Error>?
    private var readyPosterConfiguration: WorkoutVideoExportConfiguration?
    @ObservationIgnored
    var previewTask: Task<Void, Never>?
    @ObservationIgnored
    var exportTask: Task<Void, Never>?
    private var requestSerial = 0
    private var exportSerial = 0
    private var hasAppeared = false

    var canExport: Bool {
        mapPreparation != nil
            && readyPosterConfiguration == configuration
            && mapFailureMessage == nil
            && !isExporting
            && !isPreparingPoster
            && encodedVideo == nil
    }

    var canSave: Bool {
        encodedVideo != nil
    }

    var encodedVideoURL: URL? {
        encodedVideo?.url
    }

    /// The finished video for `ShareLink`: the file that saving copies.
    var sharedVideo: SharedReplayVideo? {
        encodedVideo.map(SharedReplayVideo.init(video:))
    }

    var isBusy: Bool {
        isExporting || isPreparingPoster
    }

    var canRetryPreview: Bool {
        isPreviewFailure && errorMessage != nil && !isBusy
    }

    var outputResolutionText: String {
        "\(policy.width) × \(policy.height)"
    }

    var outputAspectRatio: CGFloat {
        CGFloat(policy.width) / CGFloat(policy.height)
    }

    var outputFrameRateText: String {
        studioLocalized("\(policy.framesPerSecond) fps")
    }

    var outputSummaryText: String {
        studioLocalized("Offline H.264 MP4 · \(policy.width)×\(policy.height) · \(policy.framesPerSecond) fps · no audio")
    }

    init(
        workout: RunWorkout,
        initialConfiguration: WorkoutVideoExportConfiguration,
        analysisContext: WorkoutAnalysisContext? = nil,
        exporter: (any WorkoutVideoExportClient)? = nil,
        announcementPolicy: AccessibilityAnnouncementPolicy,
        policy: WorkoutVideoExportPolicy = .production,
        posterPolicy: WorkoutVideoExportPolicy = .poster,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        system: any VideoExportSystemSupport = NoVideoExportSystemSupport()
    ) {
        self.workout = workout
        self.analysisContext = analysisContext
        self.configuration = initialConfiguration
        self.announcementPolicy = announcementPolicy
        self.policy = policy
        self.posterPolicy = posterPolicy
        self.temporaryRoot = temporaryRoot
        self.system = system
        self.exporter = exporter ?? WorkoutVideoExporter(
            mapPreparer: MapKitWorkoutVideoMapPreparer()
        )
        self.posterAccessibilityLabel = studioLocalized("\(workout.displayName), preview loading")
    }

    func onAppear() {
        guard !hasAppeared else { return }
        hasAppeared = true
        schedulePosterPreview()
    }

    func cancel() {
        previewTask?.cancel()
        previewTask = nil
        if isExporting {
            cancelExport()
        } else {
            mapPreparationTask?.cancel()
            mapPreparationTask = nil
            requestSerial &+= 1
            isPreparingPoster = false
            if phase != .completed {
                phase = posterImage == nil ? .idle : .awaitingDestination
            }
        }
    }

    /// Request cancellation but keep the workflow busy until the exporter has
    /// acknowledged it and completed writer/temp-file cleanup.
    func cancelExport() {
        guard isExporting, !isCancelling else { return }
        isCancelling = true
        phase = .cancelling
        progress = WorkoutVideoExportProgress(
            phase: .cancelling,
            completedFrames: progress.completedFrames,
            totalFrames: progress.totalFrames
        )
        exportTask?.cancel()
    }

    func retryMap() {
        mapPreparationTask?.cancel()
        mapPreparationTask = nil
        mapFailureMessage = nil
        errorMessage = nil
        isPreviewFailure = false
        mapPreparation = nil
        readyPosterConfiguration = nil
        schedulePosterPreview(forceMapRefresh: true)
    }

    func retryPreview() {
        guard canRetryPreview else { return }
        errorMessage = nil
        isPreviewFailure = false
        readyPosterConfiguration = nil
        schedulePosterPreview(forceMapRefresh: mapPreparation == nil)
    }

    func dismissCleanup() {
        previewTask?.cancel()
        exportTask?.cancel()
        analysisContextTask?.cancel()
        profileProbeTask?.cancel()
        mapPreparationTask?.cancel()
        previewTask = nil
        analysisContextTask = nil
        profileProbeTask = nil
        mapPreparationTask = nil
        requestSerial &+= 1
        exportSerial &+= 1
        removeEncodedVideo()
    }

    func defaultFilename() -> String {
        ExportFilenameBuilder.videoReplayFilename(for: workout)
    }

    /// Reports the outcome of saving the encoded video. A successful save
    /// removes the temporary copy unless it was offered for sharing; a failed
    /// save keeps it, so the user can save again.
    func finishSaving(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            removeEncodedVideo()
            lastExportedFilename = url.lastPathComponent
            phase = .completed
            progress = WorkoutVideoExportProgress(
                phase: .completed,
                completedFrames: progress.completedFrames,
                totalFrames: progress.totalFrames
            )
            announcementPolicy.handle(.videoExportCompleted(name: url.lastPathComponent))
        case .failure(let error):
            let message = studioLocalized("Failed to save: \(error.localizedDescription)")
            errorMessage = message
            isPreviewFailure = false
            phase = .awaitingDestination
            announcementPolicy.handle(.videoExportFailed(message: message))
        }
    }

    /// The player lets go of the file before the file can be removed.
    private func removeEncodedVideo() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        encodedVideo?.discard()
        encodedVideo = nil
    }

    private static func removeTemporaryFolder(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    func isModeAvailable(_ mode: WorkoutRouteColorMode) -> Bool {
        availability.isAvailable(mode)
    }

    func unavailableReason(for mode: WorkoutRouteColorMode) -> String? {
        guard !isModeAvailable(mode) else { return nil }
        return mode.unavailableReason
    }

    func updateAvailabilityProbe() async {
        isLoadingAvailability = true
        do {
            let probe = try await resolvedProfileProbe()
            try Task.checkCancellation()
            availability = probe.availability
            isLoadingAvailability = false

            if configuration.routeColorMode != .solid,
               !availability.isAvailable(configuration.routeColorMode) {
                configuration.routeColorMode = .solid
            }
        } catch is CancellationError {
            return
        } catch {
            profileProbe = nil
            availability = .init(
                pace: false,
                heartRate: false,
                correctedElevation: false
            )
            isLoadingAvailability = false
            if configuration.routeColorMode != .solid {
                configuration.routeColorMode = .solid
            }
        }
    }

    /// Encodes into a new temporary folder and publishes `encodedVideo`.
    ///
    /// The user saves or shares the video only once it is finished, so a
    /// failed or cancelled encode never touches an existing file.
    func export() async {
        guard canExport else { return }
        errorMessage = nil
        isPreviewFailure = false
        mapFailureMessage = nil
        exportSerial &+= 1
        let serial = exportSerial
        isExporting = true
        isCancelling = false
        phase = .encoding
        progress = WorkoutVideoExportProgress(phase: .encoding)

        let config = configuration
        let map = mapPreparation
        let root = temporaryRoot
        let temporaryURL = TemporaryReplayVideo.newFolder(in: root).appendingPathComponent(defaultFilename())
        Task.detached(name: "removeStaleVideos", priority: .utility) {
            TemporaryReplayVideo.removeStale(in: root)
        }

        // The first export is when the user is asked about notifications.
        system.askForNotificationPermissionOnce()
        let system = self.system
        // Held for the whole encode, however it ends.
        let activity = system.beginExportActivity()

        let task = Task(name: "exportVideo") { [weak self] in
            let notice = await self?.encode(config, map: map, to: temporaryURL, serial: serial)
            // The system can take its time over the notice. By then the encode
            // is over: the Mac may sleep, and the video belongs to the sheet.
            system.endExportActivity(activity)
            if let notice {
                await self?.postIfInBackground(notice)
            }
        }

        exportTask = task
        await task.value
    }

    /// Encodes, publishes the result, and returns the notice of it. A
    /// cancelled export has none.
    private func encode(
        _ config: WorkoutVideoExportConfiguration,
        map: WorkoutVideoMapPreparation?,
        to temporaryURL: URL,
        serial: Int
    ) async -> VideoExportNotice? {
        let folder = temporaryURL.deletingLastPathComponent()
        // Kept only once `encodedVideo` names the finished video.
        defer {
            if encodedVideoURL != temporaryURL { Self.removeTemporaryFolder(folder) }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let result = try await exporter.export(
                workout: workout,
                configuration: config,
                destinationURL: temporaryURL,
                policy: policy,
                mapPreparation: map,
                analysisContext: await resolvedAnalysisContext()
            ) { [weak self] progressUpdate in
                await MainActor.run {
                    guard let self,
                          serial == self.exportSerial,
                          progressUpdate.phase != .completed,
                          !self.isCancelling else { return }
                    self.progress = progressUpdate
                    self.phase = progressUpdate.phase
                }
            }

            guard serial == exportSerial else { return nil }
            isExporting = false
            isCancelling = false
            exportTask = nil
            phase = .awaitingDestination
            progress = WorkoutVideoExportProgress(
                phase: .awaitingDestination,
                completedFrames: result.frameCount,
                totalFrames: result.frameCount
            )
            encodedVideo = TemporaryReplayVideo(url: temporaryURL)
            player = AVPlayer(url: temporaryURL)
            announcementPolicy.handle(.videoReadyToSaveOrShare)
            return .finished(workoutName: workout.displayName)
        } catch is CancellationError {
            finishCancelledExport(serial: serial)
            return nil
        } catch let error as WorkoutVideoExportError where error.isCancellation {
            finishCancelledExport(serial: serial)
            return nil
        } catch {
            return finishFailedExport(error, serial: serial)
        }
    }

    // MARK: - Poster

    private func handleConfigurationChange(from old: WorkoutVideoExportConfiguration) {
        guard hasAppeared else { return }
        // A finished video shows the old options.
        removeEncodedVideo()
        let appearanceChanged = configuration.appearance != old.appearance
        let colorChanged = configuration.routeColorMode != old.routeColorMode
        let durationOnly = configuration.duration != old.duration
            && !appearanceChanged
            && !colorChanged

        if appearanceChanged || colorChanged {
            mapPreparation = nil
            readyPosterConfiguration = nil
            schedulePosterPreview(forceMapRefresh: true)
        } else if durationOnly {
            readyPosterConfiguration = nil
            schedulePosterPreview(forceMapRefresh: false)
        }
    }

    /// Cancels the running preview (and, when forced, the map preparation),
    /// clears the previous outcome, and returns the new request's serial.
    private func beginPreviewRequest(forceMapRefresh: Bool) -> Int {
        previewTask?.cancel()
        if forceMapRefresh {
            mapPreparationTask?.cancel()
            mapPreparationTask = nil
        }
        requestSerial &+= 1
        let serial = requestSerial
        errorMessage = nil
        isPreviewFailure = false
        if forceMapRefresh {
            mapFailureMessage = nil
        }
        isPreparingPoster = true
        phase = forceMapRefresh || mapPreparation == nil ? .loadingMap : .renderingPoster
        return serial
    }

    private func schedulePosterPreview(forceMapRefresh: Bool = false) {
        guard hasAppeared else { return }
        let serial = beginPreviewRequest(forceMapRefresh: forceMapRefresh)

        let config = configuration
        let exporter = self.exporter
        let policy = self.policy
        let posterPolicy = self.posterPolicy
        let workout = self.workout
        let existingMap = forceMapRefresh ? nil : mapPreparation

        previewTask = Task(name: "previewVideo") { [weak self] in
            guard let self else { return }
            do {
                let context = await self.resolvedAnalysisContext()
                let probe = config.routeColorMode == .solid
                    ? nil
                    : try await self.resolvedProfileProbe()

                let map: WorkoutVideoMapPreparation
                if let existingMap {
                    map = existingMap
                } else {
                    guard serial == self.requestSerial else { return }
                    self.phase = .preparingRoute
                    let mapTask: Task<WorkoutVideoMapPreparation, Error>
                    if let activeTask = self.mapPreparationTask {
                        mapTask = activeTask
                    } else {
                        let newTask = Task(name: "prepareVideoMap") {
                            try await exporter.prepareMap(
                                workout: workout,
                                configuration: config,
                                policy: policy,
                                analysisContext: context,
                                profileProbe: probe
                            )
                        }
                        self.mapPreparationTask = newTask
                        mapTask = newTask
                    }
                    map = try await mapTask.value
                    try Task.checkCancellation()
                    guard serial == self.requestSerial else { return }
                    self.mapPreparationTask = nil
                    self.mapPreparation = map
                    self.phase = .renderingPoster
                }

                try Task.checkCancellation()
                let posterTask = Task.detached(name: "renderVideoPoster", priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try exporter.renderPosterResult(
                        workout: workout,
                        configuration: config,
                        mapPreparation: map,
                        policy: posterPolicy,
                        analysisContext: context
                    )
                }
                let poster = try await withTaskCancellationHandler {
                    try await posterTask.value
                } onCancel: {
                    posterTask.cancel()
                }

                guard serial == self.requestSerial else { return }
                self.posterImage = poster.image
                self.posterAccessibilityLabel = Self.posterAccessibilitySummary(
                    workout: workout,
                    configuration: config,
                    poster: poster
                )
                self.readyPosterConfiguration = config
                self.isPreparingPoster = false
                self.phase = .awaitingDestination
                self.mapFailureMessage = nil
                self.announcementPolicy.handle(.videoPreviewReady)
            } catch is CancellationError {
                self.finishCancelledPreview(serial: serial)
            } catch let error as WorkoutVideoExportError where error.isCancellation {
                self.finishCancelledPreview(serial: serial)
            } catch {
                self.finishFailedPreview(error, serial: serial)
            }
        }
    }

    private func resolvedAnalysisContext() async -> WorkoutAnalysisContext {
        if let analysisContext { return analysisContext }
        if let analysisContextTask {
            let context = await analysisContextTask.value
            analysisContext = context
            self.analysisContextTask = nil
            return context
        }

        let workout = self.workout
        let task = Task.detached(name: "buildVideoAnalysisContext", priority: .userInitiated) {
            WorkoutAnalysisContext(workout: workout)
        }
        analysisContextTask = task
        let context = await task.value
        analysisContext = context
        analysisContextTask = nil
        return context
    }

    private func resolvedProfileProbe() async throws -> RouteMetricProfileProbe {
        if let profileProbe { return profileProbe }
        if let profileProbeTask {
            let probe = try await profileProbeTask.value
            profileProbe = probe
            self.profileProbeTask = nil
            return probe
        }

        let workout = self.workout
        let context = await resolvedAnalysisContext()
        let builder = RouteMetricProfileBuilder()
        let task = Task.detached(name: "probeVideoRouteProfile", priority: .utility) {
            try builder.probe(
                routePoints: workout.routePoints,
                context: context,
                policy: .runningDefault,
                isCancelled: { Task.isCancelled }
            )
        }
        profileProbeTask = task
        do {
            let probe = try await task.value
            profileProbe = probe
            profileProbeTask = nil
            return probe
        } catch {
            profileProbeTask = nil
            throw error
        }
    }

    private func finishCancelledExport(serial: Int) {
        guard serial == exportSerial else { return }
        isExporting = false
        isCancelling = false
        exportTask = nil
        phase = .cancelled
        progress = WorkoutVideoExportProgress(phase: .cancelled)
        announcementPolicy.handle(.videoExportCancelled)
    }

    /// A notice only when the user is in another app: in this app the sheet
    /// already shows how the export ended.
    private func postIfInBackground(_ notice: VideoExportNotice) async {
        guard !system.isAppActive else { return }
        await system.post(notice)
    }

    private func finishFailedExport(_ error: Error, serial: Int) -> VideoExportNotice? {
        guard serial == exportSerial else { return nil }
        isExporting = false
        isCancelling = false
        exportTask = nil
        phase = .failed
        if case .mapPreparationFailed(let detail) = error as? WorkoutVideoExportError {
            mapFailureMessage = detail
        } else {
            errorMessage = error.localizedDescription
        }
        isPreviewFailure = false
        announcementPolicy.handle(.videoExportFailed(message: error.localizedDescription))
        return .failed(workoutName: workout.displayName, message: error.localizedDescription)
    }

    private func finishCancelledPreview(serial: Int) {
        guard serial == requestSerial else { return }
        isPreparingPoster = false
        phase = readyPosterConfiguration == configuration ? .awaitingDestination : .idle
    }

    private func finishFailedPreview(_ error: Error, serial: Int) {
        guard serial == requestSerial else { return }
        mapPreparationTask = nil
        isPreparingPoster = false
        phase = .failed
        readyPosterConfiguration = nil
        if case .mapPreparationFailed(let detail) = error as? WorkoutVideoExportError {
            mapFailureMessage = detail
        } else {
            errorMessage = error.localizedDescription
            isPreviewFailure = true
        }
        announcementPolicy.handle(.videoPreviewFailed(message: error.localizedDescription))
    }

    private static func posterAccessibilitySummary(
        workout: RunWorkout,
        configuration: WorkoutVideoExportConfiguration,
        poster: WorkoutVideoPoster
    ) -> String {
        let distance = DisplayFormatter.formatDistanceKm(poster.sample.distanceMeters)
        let elapsed = DisplayFormatter.formatDuration(poster.sample.elapsedSeconds)
        let appearance = configuration.appearance.displayName
        let routeColor = poster.effectiveRouteColorMode.displayName
        return studioLocalized("\(workout.displayName), \(appearance) appearance, \(routeColor) route color, midpoint \(distance), elapsed \(elapsed)")
    }
}
