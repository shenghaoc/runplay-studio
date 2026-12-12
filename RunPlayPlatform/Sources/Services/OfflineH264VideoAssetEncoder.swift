import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os
import RunPlayCore

/// Renders frames on demand into a caller-owned BGRA pixel buffer.
///
/// Implementations must not retain frames or pixel buffers, must not hop to
/// the main actor for rendering, and must not escape locked pixel-buffer memory.
public protocol OfflineVideoFrameProviding: Sendable {
    var frameCount: Int { get }

    func renderFrame(
        at frameIndex: Int,
        into pixelBuffer: CVPixelBuffer
    ) throws
}

/// Low-level H.264 MP4 writer with temporary-file transaction and exact media
/// validation. Domain-agnostic: knows nothing about workouts, routes, or maps.
public struct OfflineH264VideoAssetEncoder: Sendable {
    public init() {}

    private var fileManager: FileManager { .default }

    /// Encode frames from `provider` into a validated file-backed MP4.
    public func export(
        frameCount: Int,
        policy: WorkoutVideoExportPolicy,
        destinationURL: URL,
        expectedOutputDurationSeconds: Double,
        progress: @Sendable (WorkoutVideoExportProgress) async -> Void,
        provider: any OfflineVideoFrameProviding
    ) async throws -> WorkoutVideoExportResult {
        try policy.validate()
        guard frameCount >= 2 else {
            throw WorkoutVideoExportError.invalidConfiguration(
                platformLocalized("Video requires at least two frames")
            )
        }
        guard provider.frameCount == frameCount else {
            throw WorkoutVideoExportError.invalidConfiguration(
                platformLocalized("Frame provider count \(provider.frameCount) does not match plan \(frameCount)")
            )
        }

        let temporaryURL = makeTemporaryURL(near: destinationURL)
        let signpost = Signposts.export.beginInterval(
            "export", id: Signposts.export.makeSignpostID(), "\(frameCount) frames"
        )
        defer { Signposts.export.endInterval("export", signpost) }

        do {
            try await encode(
                frameCount: frameCount,
                policy: policy,
                temporaryURL: temporaryURL,
                progress: progress,
                provider: provider
            )

            try Task.checkCancellation()
            await progress(WorkoutVideoExportProgress(
                phase: .finalizing,
                completedFrames: frameCount,
                totalFrames: frameCount
            ))
            try await validateOutput(
                url: temporaryURL,
                policy: policy,
                frameCount: frameCount,
                expectedOutputDurationSeconds: expectedOutputDurationSeconds
            )

            try Task.checkCancellation()
            let attrs = try fileManager.attributesOfItem(atPath: temporaryURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            try Task.checkCancellation()
            try publish(temporaryURL: temporaryURL, to: destinationURL)

            let result = WorkoutVideoExportResult(
                url: destinationURL,
                filename: destinationURL.lastPathComponent,
                fileSizeBytes: size,
                outputDurationSeconds: expectedOutputDurationSeconds,
                frameCount: frameCount,
                width: policy.width,
                height: policy.height,
                framesPerSecond: policy.framesPerSecond
            )
            await progress(WorkoutVideoExportProgress(
                phase: .completed,
                completedFrames: frameCount,
                totalFrames: frameCount
            ))
            return result
        } catch {
            if fileManager.fileExists(atPath: temporaryURL.path) {
                try? fileManager.removeItem(at: temporaryURL)
            }

            if Task.isCancelled || error is CancellationError {
                throw WorkoutVideoExportError.cancelled
            }
            if let videoError = error as? WorkoutVideoExportError {
                throw videoError
            }
            throw WorkoutVideoExportError.finalizationFailed(error.localizedDescription)
        }
    }

    // MARK: - Encode

    private func encode(
        frameCount: Int,
        policy: WorkoutVideoExportPolicy,
        temporaryURL: URL,
        progress: @Sendable (WorkoutVideoExportProgress) async -> Void,
        provider: any OfflineVideoFrameProviding
    ) async throws {
        if fileManager.fileExists(atPath: temporaryURL.path) {
            try fileManager.removeItem(at: temporaryURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: temporaryURL, fileType: .mp4)
        } catch {
            throw WorkoutVideoExportError.writerCreationFailed(error.localizedDescription)
        }

        writer.metadata = []
        writer.shouldOptimizeForNetworkUse = false

        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: policy.averageBitRate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ]
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: policy.width,
            AVVideoHeightKey: policy.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else {
            throw WorkoutVideoExportError.cannotAddVideoInput
        }
        writer.add(input)

        let sourceAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: policy.width,
            kCVPixelBufferHeightKey as String: policy.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: sourceAttributes
        )

        guard writer.startWriting() else {
            let detail = writer.error?.localizedDescription ?? "unknown writer error"  // l10n-exempt: AVFoundation fallback detail for the export error, a developer diagnostic
            throw WorkoutVideoExportError.cannotStartWriting(detail)
        }
        defer {
            if writer.status == .writing || writer.status == .unknown {
                writer.cancelWriting()
            }
        }
        writer.startSession(atSourceTime: .zero)

        await progress(WorkoutVideoExportProgress(
            phase: .encoding,
            completedFrames: 0,
            totalFrames: frameCount
        ))

        let timescale = CMTimeScale(policy.framesPerSecond)
        let pool = adaptor.pixelBufferPool
        // One ID per export keeps two concurrent exports' frame intervals apart.
        let signpostID = Signposts.export.makeSignpostID()
        for frameIndex in 0..<frameCount {
            try Task.checkCancellation()
            try await waitUntilReady(
                input: input,
                writer: writer,
                frameIndex: frameIndex,
                signpostID: signpostID
            )
            try Task.checkCancellation()

            let buffer = try Self.makePixelBuffer(pool: pool, policy: policy, sourceAttributes: sourceAttributes)
            try Signposts.export.withIntervalSignpost("render", id: signpostID) {
                try Self.render(frameAt: frameIndex, into: buffer, provider: provider)
            }

            let time = CMTime(value: CMTimeValue(frameIndex), timescale: timescale)
            let appended = Signposts.export.withIntervalSignpost("append", id: signpostID) {
                adaptor.append(buffer, withPresentationTime: time)
            }
            guard appended else {
                let detail = writer.error?.localizedDescription ?? "append failed"  // l10n-exempt: AVFoundation fallback detail for the export error, a developer diagnostic
                throw WorkoutVideoExportError.frameAppendFailed(frameIndex, detail)
            }

            let completed = frameIndex + 1
            if completed == frameCount
                || completed % policy.progressUpdateStride == 0 {
                await progress(WorkoutVideoExportProgress(
                    phase: .encoding,
                    completedFrames: completed,
                    totalFrames: frameCount
                ))
            }
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(
            value: CMTimeValue(frameCount),
            timescale: timescale
        ))

        try await Self.finishWriting(writer)
    }

    /// One pixel buffer from the adaptor's pool, or a newly created one when
    /// the adaptor has no pool.
    private static func makePixelBuffer(
        pool: CVPixelBufferPool?, policy: WorkoutVideoExportPolicy, sourceAttributes: [String: Any]
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let poolStatus: CVReturn
        if let pool {
            poolStatus = CVPixelBufferPoolCreatePixelBuffer(
                kCFAllocatorDefault,
                pool,
                &pixelBuffer
            )
        } else {
            poolStatus = CVPixelBufferCreate(
                kCFAllocatorDefault,
                policy.width,
                policy.height,
                kCVPixelFormatType_32BGRA,
                sourceAttributes as CFDictionary,
                &pixelBuffer
            )
        }
        guard poolStatus == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw WorkoutVideoExportError.pixelBufferAllocationFailed
        }
        return buffer
    }

    /// Renders one frame; a provider error that is not an export error
    /// becomes a frame-rendering failure.
    private static func render(
        frameAt frameIndex: Int, into buffer: CVPixelBuffer, provider: any OfflineVideoFrameProviding
    ) throws {
        do {
            try provider.renderFrame(at: frameIndex, into: buffer)
        } catch let error as WorkoutVideoExportError {
            throw error
        } catch {
            throw WorkoutVideoExportError.frameRenderingFailed(error.localizedDescription)
        }
    }

    /// Finishes the file, cancelling the writer if the task is cancelled.
    private static func finishWriting(_ writer: AVAssetWriter) async throws {
        nonisolated(unsafe) let finishingWriter = writer
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                finishingWriter.finishWriting {
                    switch finishingWriter.status {
                    case .completed:
                        continuation.resume()
                    case .cancelled:
                        continuation.resume(throwing: WorkoutVideoExportError.cancelled)
                    case .failed:
                        let detail = finishingWriter.error?.localizedDescription
                            ?? "finishWriting failed"  // l10n-exempt: AVFoundation fallback detail for the export error, a developer diagnostic
                        continuation.resume(
                            throwing: WorkoutVideoExportError.finalizationFailed(detail)
                        )
                    default:
                        continuation.resume(
                            throwing: WorkoutVideoExportError.finalizationFailed(
                                "Unexpected writer status \(finishingWriter.status.rawValue)"
                            )
                        )
                    }
                }
            }
        } onCancel: {
            finishingWriter.cancelWriting()
        }
    }

    private func waitUntilReady(
        input: AVAssetWriterInput,
        writer: AVAssetWriter,
        frameIndex: Int,
        signpostID: OSSignpostID
    ) async throws {
        let signpost = Signposts.export.beginInterval("waitUntilReady", id: signpostID)
        defer { Signposts.export.endInterval("waitUntilReady", signpost) }
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            if writer.status == .failed {
                let detail = writer.error?.localizedDescription ?? "writer failed while waiting"  // l10n-exempt: AVFoundation fallback detail for the export error, a developer diagnostic
                throw WorkoutVideoExportError.frameAppendFailed(frameIndex, detail)
            }
            if writer.status == .cancelled {
                throw WorkoutVideoExportError.cancelled
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try Task.checkCancellation()
    }

    // MARK: - Validation

    private func validateOutput(
        url: URL,
        policy: WorkoutVideoExportPolicy,
        frameCount: Int,
        expectedOutputDurationSeconds: Double
    ) async throws {
        try Task.checkCancellation()
        guard fileManager.fileExists(atPath: url.path) else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Temporary output file is missing")
            )
        }
        let attrs = try fileManager.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Temporary output file is empty")
            )
        }

        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        try Task.checkCancellation()
        guard videoTracks.count == 1 else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Expected exactly one video track, found \(videoTracks.count)")
            )
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard audioTracks.isEmpty else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Output must not contain an audio track")
            )
        }

        let duration = try await asset.load(.duration)
        try Task.checkCancellation()
        guard duration.isNumeric, !duration.isIndefinite else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Output duration is not finite")
            )
        }
        let durationSeconds = CMTimeGetSeconds(duration)
        let expected = expectedOutputDurationSeconds
        let tolerance = 1.0 / Double(policy.framesPerSecond) + 0.01
        guard abs(durationSeconds - expected) <= tolerance else {
            let actualText = String(format: "%.3f", durationSeconds)
            let expectedText = String(format: "%.3f", expected)
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Duration \(actualText)s outside expected range around \(expectedText)s")
            )
        }

        let track = videoTracks[0]
        try await validateVideoFormat(of: track, policy: policy)

        try await validateFrameSamples(
            asset: asset,
            track: track,
            frameCount: frameCount,
            policy: policy
        )
    }

    /// The track has the policy's dimensions, an H.264 format at the
    /// policy's frame rate, and colour primaries, transfer function and
    /// matrix metadata.
    private func validateVideoFormat(of track: AVAssetTrack, policy: WorkoutVideoExportPolicy) async throws {
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        try Task.checkCancellation()
        let transformed = naturalSize.applying(preferredTransform)
        let width = Int(abs(transformed.width).rounded())
        let height = Int(abs(transformed.height).rounded())
        guard width == policy.width, height == policy.height else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Dimensions \(width)×\(height) do not match \(policy.width)×\(policy.height)")
            )
        }

        let formatDescriptions = try await track.load(.formatDescriptions)
        guard let format = formatDescriptions.first else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Video track has no format description")
            )
        }
        guard CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264 else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Video track is not H.264")
            )
        }
        let nominalFrameRate = try await track.load(.nominalFrameRate)
        guard abs(Double(nominalFrameRate) - Double(policy.framesPerSecond)) <= 0.01 else {
            let frameRateText = "\(nominalFrameRate)"
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Frame rate \(frameRateText) does not match \(policy.framesPerSecond) fps")
            )
        }
        guard CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
        ) != nil,
        CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) != nil,
        CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix
        ) != nil else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Video track is missing required color metadata")
            )
        }
    }

    private func validateFrameSamples(
        asset: AVURLAsset,
        track: AVAssetTrack,
        frameCount: Int,
        policy: WorkoutVideoExportPolicy
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Could not inspect encoded video samples")
            )
        }
        reader.add(output)
        guard reader.startReading() else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Could not read encoded video samples")
            )
        }

        var samplesRead = 0
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferIsValid(sample) else {
                reader.cancelReading()
                throw WorkoutVideoExportError.validationFailed(
                    platformLocalized("Video contains an invalid encoded sample")
                )
            }
            samplesRead += CMSampleBufferGetNumSamples(sample)
            if samplesRead % max(1, policy.framesPerSecond) == 0 {
                try Task.checkCancellation()
            }
        }
        guard reader.status == .completed else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Could not finish reading encoded video samples")
            )
        }
        guard samplesRead == frameCount else {
            throw WorkoutVideoExportError.validationFailed(
                platformLocalized("Frame count \(samplesRead) does not match \(frameCount)")
            )
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        nonisolated(unsafe) let cancellationGenerator = generator
        let finalFrameTime = Double(frameCount - 1) / Double(policy.framesPerSecond)
        let sampleTimes = [
            CMTime.zero,
            CMTime(
                seconds: finalFrameTime / 2,
                preferredTimescale: CMTimeScale(policy.framesPerSecond * 1_000)
            ),
            CMTime(
                seconds: finalFrameTime,
                preferredTimescale: CMTimeScale(policy.framesPerSecond * 1_000)
            ),
        ]
        for time in sampleTimes {
            try Task.checkCancellation()
            _ = try await withTaskCancellationHandler {
                try await generator.image(at: time)
            } onCancel: {
                cancellationGenerator.cancelAllCGImageGeneration()
            }
        }
    }

    // MARK: - File transaction

    private func makeTemporaryURL(near destination: URL) -> URL {
        let directory = destination.deletingLastPathComponent()
        let base = directory.path.isEmpty ? fileManager.temporaryDirectory : directory
        return base.appendingPathComponent(
            "runplay-video-\(UUID().uuidString).mp4",
            isDirectory: false
        )
    }

    private func publish(temporaryURL: URL, to destinationURL: URL) throws {
        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: destinationURL)
            }
        } catch {
            throw WorkoutVideoExportError.destinationWriteFailed(error.localizedDescription)
        }
    }
}
