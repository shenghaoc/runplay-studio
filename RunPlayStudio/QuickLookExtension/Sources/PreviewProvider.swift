import QuickLookUI
import RunPlayCore
import UniformTypeIdentifiers

/// The Quick Look preview of a GPX, TCX or FIT file, shown by Finder.
///
/// macOS runs this class in the extension's sandboxed process, which can read
/// the previewed file and has no network. `RunPlayCore` reads the file with
/// the app's importers and makes the page; this class only hands it over.
nonisolated final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let preview = await WorkoutFilePreview.load(fileAt: request.fileURL)
        let page = WorkoutFilePreviewPage(preview)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: WorkoutFilePreviewPage.contentSize
        ) { reply in
            if let routePNG = page.routePNG {
                reply.attachments = [
                    WorkoutFilePreviewPage.routeImageName: QLPreviewReplyAttachment(data: routePNG, contentType: .png),
                ]
            }
            return Data(page.html.utf8)
        }
        reply.title = preview.title
        return reply
    }
}
