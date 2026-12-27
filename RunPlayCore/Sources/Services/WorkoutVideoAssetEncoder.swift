import CoreGraphics
import CoreVideo
import Foundation

/// Single-workout video frame provider for the shared H.264 writer.
private struct WorkoutVideoFrameProvider: OfflineVideoFrameProviding {
    let plan: WorkoutVideoFramePlan
    let sampler: WorkoutVideoReplaySampler
    let map: WorkoutVideoMapPreparation
    let mapSize: CGSize
    let title: String
    let dateText: String
    let configuration: WorkoutVideoExportConfiguration
    let frameRenderer: WorkoutVideoFrameRenderer
    let panelRenderer: any WorkoutVideoPanelRendering
    let frameSize: CGSize

    var frameCount: Int { plan.frameCount }

    func frameDrawing(at frameIndex: Int) async throws -> @Sendable (CVPixelBuffer) throws -> Void {
        let sample = sampler.sample(frameIndex: frameIndex, plan: plan)
        let model = WorkoutVideoFrameModel.make(
            sample: sample,
            markerPixel: map.markerPixel(for: sample),
            workoutTitle: title,
            workoutDateText: dateText,
            appearance: configuration.appearance,
            routeColorMode: map.effectiveRouteColorMode
        )
        let panels = try await panelRenderer.panels(for: model, frameSize: frameSize)
        return { [frameRenderer, map, mapSize] pixelBuffer in
            try frameRenderer.render(
                frame: model,
                staticMap: map.staticMapImage,
                panels: panels,
                into: pixelBuffer,
                mapSize: mapSize
            )
        }
    }
}

/// Owns single-workout sampling/frame-model construction and delegates H.264
/// writing and the temporary-file transaction to
/// `OfflineH264VideoAssetEncoder`.
struct WorkoutVideoAssetEncoder: Sendable {
    let frameRenderer: WorkoutVideoFrameRenderer
    let panelRenderer: any WorkoutVideoPanelRendering
    private let writer: OfflineH264VideoAssetEncoder

    init(
        frameRenderer: WorkoutVideoFrameRenderer,
        panelRenderer: any WorkoutVideoPanelRendering,
        writer: OfflineH264VideoAssetEncoder = OfflineH264VideoAssetEncoder()
    ) {
        self.frameRenderer = frameRenderer
        self.panelRenderer = panelRenderer
        self.writer = writer
    }

    func export(
        plan: WorkoutVideoFramePlan,
        policy: WorkoutVideoExportPolicy,
        sampler: WorkoutVideoReplaySampler,
        map: WorkoutVideoMapPreparation,
        title: String,
        dateText: String,
        configuration: WorkoutVideoExportConfiguration,
        destinationURL: URL,
        progress: @Sendable (WorkoutVideoExportProgress) async -> Void
    ) async throws -> WorkoutVideoExportResult {
        let provider = WorkoutVideoFrameProvider(
            plan: plan,
            sampler: sampler,
            map: map,
            mapSize: CGSize(width: map.pixelWidth, height: map.pixelHeight),
            title: title,
            dateText: dateText,
            configuration: configuration,
            frameRenderer: frameRenderer,
            panelRenderer: panelRenderer,
            frameSize: CGSize(width: policy.width, height: policy.height)
        )
        return try await writer.export(
            frameCount: plan.frameCount,
            policy: policy,
            destinationURL: destinationURL,
            expectedOutputDurationSeconds: plan.outputDurationSeconds,
            progress: progress,
            provider: provider
        )
    }
}
