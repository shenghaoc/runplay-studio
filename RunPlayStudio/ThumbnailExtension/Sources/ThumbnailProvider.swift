import QuickLookThumbnailing
import RunPlayCore

/// The Finder thumbnail of a GPX, TCX or FIT file: its route line.
///
/// macOS runs this class in the extension's sandboxed process, which can read
/// the file and has no network. `RunPlayCore` reads the file with the app's
/// importers and draws the picture, as it does for the Quick Look preview.
nonisolated final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        let url = request.fileURL
        let size = request.maximumSize
        // Quick Look allows the handler to be called later, from any thread.
        // Its type does not say so.
        nonisolated(unsafe) let handler = handler
        Task.detached(name: "workoutFileThumbnail") {
            guard let thumbnail = await WorkoutFileThumbnail.load(fileAt: url) else {
                // No reply: Finder keeps the file's normal icon.
                handler(nil, CocoaError(.fileReadUnknown))
                return
            }
            handler(QLThumbnailReply(contextSize: size) { context in
                // The context is in pixels: `size` times the request's scale.
                thumbnail.draw(in: context, size: CGSize(width: context.width, height: context.height))
                return true
            }, nil)
        }
    }
}
