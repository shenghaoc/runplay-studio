import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Renders frames on demand into a caller-owned BGRA pixel buffer.
public protocol OfflineVideoFrameProviding: Sendable {
    var frameCount: Int { get }

    /// The drawing of frame `frameIndex`. Work that suspends, such as text
    /// drawn on the main actor, belongs here. The returned drawing must not
    /// retain the pixel buffer or escape its locked memory.
    func frameDrawing(at frameIndex: Int) async throws -> @Sendable (CVPixelBuffer) throws -> Void
}

/// Low-level H.264 MP4 writer with a temporary-file transaction. The file is
/// good when `AVAssetWriter` finishes with status `completed`.
/// Domain-agnostic: knows nothing about workouts, routes, or maps.
public struct OfflineH264VideoAssetEncoder: Sendable {
    public init() {}

    private var fileManager: FileManager { .default }

    /// Encode frames from `provider` into a file-backed MP4.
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
                coreLocalized("Video requires at least two frames")
            )
        }
        guard provider.frameCount == frameCount else {
            throw WorkoutVideoExportError.invalidConfiguration(
                coreLocalized("Frame provider count \(provider.frameCount) does not match plan \(frameCount)")
            )
        }

        let temporaryURL = makeTemporaryURL(near: destinationURL)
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

        // Not a real-time source: the receiver's async append waits for the
        // input, and AVAssetWriterInput defaults to non-real-time.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        guard writer.canAdd(input) else {
            throw WorkoutVideoExportError.cannotAddVideoInput
        }

        // BGRA frames of the policy's size, backed by IOSurface.
        var sourceAttributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: policy.width, height: policy.height)
        )
        sourceAttributes.backing = .ioSurface
        // The receiver adds the input to the writer.
        let receiver = writer.inputPixelBufferReceiver(
            for: input,
            pixelBufferAttributes: sourceAttributes
        )

        do {
            try writer.start()
        } catch {
            throw WorkoutVideoExportError.cannotStartWriting(error.localizedDescription)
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
        let pool = receiver.pixelBufferPool
        for frameIndex in 0..<frameCount {
            try Task.checkCancellation()

            let buffer = try Self.makePixelBuffer(pool: pool, sourceAttributes: sourceAttributes)
            try await Self.render(frameAt: frameIndex, into: buffer, provider: provider)
            try Task.checkCancellation()

            let time = CMTime(value: CMTimeValue(frameIndex), timescale: timescale)
            try await append(
                CVReadOnlyPixelBuffer(buffer),
                at: time,
                to: receiver,
                writer: writer,
                frameIndex: frameIndex
            )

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

        receiver.finish()
        writer.endSession(atSourceTime: CMTime(
            value: CMTimeValue(frameCount),
            timescale: timescale
        ))

        try await Self.finishWriting(writer)
    }

    /// One pixel buffer from the receiver's pool, or a newly created one when
    /// the receiver has no pool.
    private static func makePixelBuffer(
        pool: CVMutablePixelBuffer.Pool?, sourceAttributes: CVPixelBufferCreationAttributes
    ) throws -> CVMutablePixelBuffer {
        do {
            if let pool {
                return try pool.makeMutablePixelBuffer()
            }
            return try CVMutablePixelBuffer(sourceAttributes)
        } catch {
            throw WorkoutVideoExportError.pixelBufferAllocationFailed
        }
    }

    /// Renders one frame; a provider error that is not an export error
    /// becomes a frame-rendering failure.
    private static func render(
        frameAt frameIndex: Int, into buffer: borrowing CVMutablePixelBuffer, provider: any OfflineVideoFrameProviding
    ) async throws {
        do {
            let draw = try await provider.frameDrawing(at: frameIndex)
            try buffer.withUnsafeBuffer { try draw($0) }
        } catch let error as WorkoutVideoExportError {
            throw error
        } catch {
            throw WorkoutVideoExportError.frameRenderingFailed(error.localizedDescription)
        }
    }

    /// Finishes the file, cancelling the writer if the task is cancelled.
    private static func finishWriting(_ writer: AVAssetWriter) async throws {
        // AVAssetWriter is non-Sendable and the cancellation handler runs concurrently with
        // finishWriting(); there is no safe form (AVFoundation's own export(to:as:) does the same).
        nonisolated(unsafe) let cancellingWriter = writer
        await withTaskCancellationHandler {
            await writer.finishWriting()
        } onCancel: {
            unsafe cancellingWriter.cancelWriting()
        }
        switch writer.status {
        case .completed:
            return
        case .cancelled:
            throw WorkoutVideoExportError.cancelled
        case .failed:
            let detail = writer.error?.localizedDescription
                ?? "finishWriting failed"  // l10n-exempt: AVFoundation fallback detail for the export error, a developer diagnostic
            throw WorkoutVideoExportError.finalizationFailed(detail)
        default:
            throw WorkoutVideoExportError.finalizationFailed(
                "Unexpected writer status \(writer.status.rawValue)"
            )
        }
    }

    /// Appends one frame. The receiver's append suspends until the input
    /// can take more data.
    private func append(
        _ frame: CVReadOnlyPixelBuffer,
        at time: CMTime,
        to receiver: AVAssetWriterInput.PixelBufferReceiver,
        writer: AVAssetWriter,
        frameIndex: Int
    ) async throws {
        do {
            try await receiver.append(frame, with: time)
        } catch {
            if writer.status == .cancelled {
                throw WorkoutVideoExportError.cancelled
            }
            throw WorkoutVideoExportError.frameAppendFailed(frameIndex, error.localizedDescription)
        }
        try Task.checkCancellation()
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
