import AVFoundation
import CoreGraphics
import Foundation
import Testing
import os
@testable import RunPlayCore

#if DEBUG
// The synthetic preparer these tests inject is compiled only in DEBUG
// builds (see WorkoutVideoMapPreparation.swift); guard the whole suite so
// release-mode test builds — used by every benchmark script — still compile.
@Suite struct WorkoutVideoExporterTests {
    @Test func testUnitPolicyExportWithMatchingDuration() async throws {
        // 15 s × 10 fps = 150 frames under a raised test ceiling.
        let exportPolicy = WorkoutVideoExportPolicy(
            width: 320,
            height: 180,
            framesPerSecond: 10,
            averageBitRate: 400_000,
            maximumFrameCount: 200,
            progressUpdateStride: 5
        )

        let workout = sampleWorkout()
        let exporter = WorkoutVideoExporter(
            mapPreparer: SyntheticWorkoutVideoMapPreparer()
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-video-export-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        try Data("existing destination".utf8).write(to: destination)

        let progressBox = ProgressBox()
        let result: WorkoutVideoExportResult
        do {
            result = try await exporter.export(
                workout: workout,
                configuration: WorkoutVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: .dark,
                    routeColorMode: .solid
                ),
                destinationURL: destination,
                policy: exportPolicy,
                mapPreparation: nil,
                analysisContext: nil
            ) { progress in
                progressBox.record(progress)
            }
        } catch {
            Issue.record("Exporter failed: \(error)")
            return
        }

        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(result.fileSizeBytes > 0)
        #expect(result.frameCount == 150)
        #expect(result.width == 320)
        #expect(result.height == 180)
        #expect(result.framesPerSecond == 10)
        #expect(progressBox.maxCompleted == 150)
        #expect(progressBox.lastPhase == .completed)
        #expect(result.filename == destination.lastPathComponent)

        let asset = AVURLAsset(url: destination)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        #expect(audioTracks.isEmpty)

        let duration = try await asset.load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        #expect(abs(seconds - 15) <= 0.11)

        let track = try #require(videoTracks.first)
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        #expect(abs(nominalFrameRate - 10) <= 0.01)
        let descriptions = try await track.load(.formatDescriptions)
        let description = try #require(descriptions.first)
        #expect(
            CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_H264
        )
        #expect(
            CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
        ) != nil
        )

        // Destination move leaves a playable file.
        let moved = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-video-moved-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: moved) }
        do {
            try FileManager.default.moveItem(at: destination, to: moved)
        } catch {
            Issue.record("Moving completed output failed: \(error)")
            return
        }
        let movedAsset = AVURLAsset(url: moved)
        let movedTracks = try await movedAsset.loadTracks(withMediaType: .video)
        #expect(movedTracks.count == 1)
    }

    @Test func testCancellationCleansTemporaryFile() async throws {
        let exportPolicy = WorkoutVideoExportPolicy(
            width: 320,
            height: 180,
            framesPerSecond: 10,
            averageBitRate: 400_000,
            maximumFrameCount: 200,
            progressUpdateStride: 1
        )
        let workout = sampleWorkout()
        let exporter = WorkoutVideoExporter(
            mapPreparer: SyntheticWorkoutVideoMapPreparer()
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-video-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("existing.mp4")
        let original = Data("preserve me".utf8)
        try original.write(to: destination)
        let gate = EncodingPauseGate()

        let task = Task {
            try await exporter.export(
                workout: workout,
                configuration: WorkoutVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: .light,
                    routeColorMode: .solid
                ),
                destinationURL: destination,
                policy: exportPolicy,
                mapPreparation: nil,
                analysisContext: nil
            ) { progress in
                if progress.phase == .encoding, progress.completedFrames > 0 {
                    await gate.pauseOnce()
                }
            }
        }
        await gate.waitUntilPaused()
        task.cancel()
        await gate.release()
        do {
            _ = try await task.value
            Issue.record("Expected deterministic cancellation")
        } catch is CancellationError {
            // Expected.
        } catch let error as WorkoutVideoExportError where error.isCancellation {
            // Expected.
        } catch {
            Issue.record("Unexpected cancellation error: \(error)")
        }
        #expect(try Data(contentsOf: destination) == original)
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("runplay-video-") }
        #expect(leftovers.isEmpty, "Temporary files remain: \(leftovers)")
    }

    @Test func testFinalizationCancellationIsNormalizedAndPreservesDestination() async throws {
        let exportPolicy = WorkoutVideoExportPolicy(
            width: 320,
            height: 180,
            framesPerSecond: 10,
            averageBitRate: 400_000,
            maximumFrameCount: 200,
            progressUpdateStride: 10
        )
        let workout = sampleWorkout()
        let exporter = WorkoutVideoExporter(
            mapPreparer: SyntheticWorkoutVideoMapPreparer()
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "runplay-video-finalize-cancel-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("existing.mp4")
        let original = Data("preserve me during validation".utf8)
        try original.write(to: destination)
        let gate = EncodingPauseGate()

        let task = Task {
            try await exporter.export(
                workout: workout,
                configuration: WorkoutVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: .light,
                    routeColorMode: .solid
                ),
                destinationURL: destination,
                policy: exportPolicy,
                mapPreparation: nil,
                analysisContext: nil
            ) { progress in
                if progress.phase == .finalizing {
                    await gate.pauseOnce()
                }
            }
        }
        await gate.waitUntilPaused()
        task.cancel()
        await gate.release()

        do {
            _ = try await task.value
            Issue.record("Expected finalization cancellation")
        } catch let error as WorkoutVideoExportError {
            #expect(error == .cancelled)
        } catch {
            Issue.record("Unexpected finalization cancellation error: \(error)")
        }

        #expect(try Data(contentsOf: destination) == original)
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("runplay-video-") }
        #expect(leftovers.isEmpty, "Temporary files remain: \(leftovers)")
    }

    @Test func testMapFailureSurfacesStructuredError() async throws {
        let exporter = WorkoutVideoExporter(
            mapPreparer: FailingVideoMapPreparer()
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-video-fail-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }

        do {
            _ = try await exporter.export(
                workout: sampleWorkout(),
                configuration: WorkoutVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: .light,
                    routeColorMode: .solid
                ),
                destinationURL: destination,
                policy: WorkoutVideoExportPolicy(
                    width: 320,
                    height: 180,
                    framesPerSecond: 10,
                    averageBitRate: 400_000,
                    maximumFrameCount: 200
                ),
                mapPreparation: nil
            ) { _ in }
            Issue.record("Expected map failure")
        } catch let error as WorkoutVideoExportError {
            guard case .mapPreparationFailed = error else {
                Issue.record("Unexpected error \(error)")
                return
            }
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func testPosterCarriesTheMapAttribution() async throws {
        let workout = sampleWorkout()
        let exporter = WorkoutVideoExporter(
            mapPreparer: SyntheticWorkoutVideoMapPreparer()
        )
        // The sheet prepares the map at the video size and renders the poster
        // from it at half size.
        let map = try await exporter.prepareMap(
            workout: workout,
            configuration: WorkoutVideoExportConfiguration(),
            policy: .production
        )
        for appearance in PNGSummaryExportAppearance.allCases {
            let poster = try exporter.renderPosterResult(
                workout: workout,
                configuration: WorkoutVideoExportConfiguration(
                    duration: .fifteenSeconds,
                    appearance: appearance,
                    routeColorMode: .solid
                ),
                mapPreparation: map,
                policy: .poster
            )
            #expect(poster.image.width == WorkoutVideoExportPolicy.poster.width)
            try VideoFramePixels.assertCredit(
                try VideoMapAttribution.badge(for: appearance),
                isDrawnClearIn: poster.image,
                "\(appearance) poster"
            )
        }
    }

    @Test func testNoUsableRouteRejected() async {
        let exporter = WorkoutVideoExporter(
            mapPreparer: SyntheticWorkoutVideoMapPreparer()
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("runplay-video-empty-\(UUID().uuidString).mp4")
        do {
            _ = try await exporter.export(
                workout: RunWorkout(routePoints: []),
                configuration: WorkoutVideoExportConfiguration(),
                destinationURL: destination,
                policy: .unitTest,
                mapPreparation: nil
            ) { _ in }
            Issue.record("Expected eligibility failure")
        } catch let error as WorkoutVideoExportError {
            // No route point has a valid coordinate, so the route check
            // answers before the timeline check.
            #expect(error == .noUsableRoute)
        } catch {
            Issue.record("Unexpected \(error)")
        }
    }

    private func sampleWorkout() -> RunWorkout {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var points: [RoutePoint] = []
        for i in 0..<30 {
            let index = Double(i)
            points.append(
                RoutePoint(
                    timestamp: start.addingTimeInterval(index * 4),
                    latitude: 37.77 + index * 0.00012,
                    longitude: -122.42 + index * 0.0001,
                    altitudeMeters: 15 + index * 0.1,
                    distanceFromStartMeters: index * 15,
                    elapsedSeconds: index * 4,
                    paceSecondsPerKilometer: 280,
                    heartRateBPM: 140
                )
            )
        }
        return RunWorkout(
            metadata: WorkoutMetadata(name: "Encoder Test", activityType: "run", startDate: start),
            source: .json,
            routePoints: points,
            summary: RunSummary(
                totalDistanceMeters: 435,
                totalElapsedSeconds: 116,
                averagePaceSecondsPerKilometer: 280
            )
        )
    }
}

private struct FailingVideoMapPreparer: WorkoutVideoMapPreparing {
    func prepare(
        request: WorkoutVideoMapPreparationRequest
    ) async throws -> WorkoutVideoMapPreparation {
        throw WorkoutMapSnapshotError.snapshotFailed("synthetic map failure")
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let box = OSAllocatedUnfairLock(initialState: 0)
    private let phaseBox = OSAllocatedUnfairLock<WorkoutVideoExportPhase?>(
        initialState: nil
    )

    var maxCompleted: Int {
        box.withLock { $0 }
    }

    var lastPhase: WorkoutVideoExportPhase? {
        phaseBox.withLock { $0 }
    }

    func record(_ progress: WorkoutVideoExportProgress) {
        box.withLock { $0 = max($0, progress.completedFrames) }
        phaseBox.withLock { $0 = progress.phase }
    }
}

private actor EncodingPauseGate {
    private var paused = false
    private var released = false
    private var pausedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func pauseOnce() async {
        guard !paused else { return }
        paused = true
        pausedWaiters.forEach { $0.resume() }
        pausedWaiters.removeAll()
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilPaused() async {
        guard !paused else { return }
        await withCheckedContinuation { continuation in
            pausedWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}
#endif
