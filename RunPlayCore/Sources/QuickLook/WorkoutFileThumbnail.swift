import CoreGraphics
import Foundation

/// The Finder thumbnail of a workout file: the route line on a light card.
///
/// It reads the file as the Quick Look preview does, with the app's importers
/// and a time limit, and draws the same route picture.
public struct WorkoutFileThumbnail: Sendable, Equatable {
    public let route: WorkoutFilePreviewRoute

    /// Finder asks for many thumbnails at once, so a file gets less time than
    /// a preview does.
    public static let defaultTimeLimit: Duration = .seconds(5)

    /// `nil` when the file has no route to draw: it is damaged, too large,
    /// not a run, slow to read, or a run without positions. Finder then
    /// shows the file's normal icon.
    public static func load(
        fileAt url: URL,
        timeLimit: Duration = defaultTimeLimit,
        importer: @escaping @Sendable (URL) throws -> RunWorkout = WorkoutImporterFactory.importWorkout(from:)
    ) async -> WorkoutFileThumbnail? {
        let preview = await WorkoutFilePreview.load(fileAt: url, timeLimit: timeLimit, importer: importer)
        return preview.route.map(WorkoutFileThumbnail.init(route:))
    }

    /// The card inside a picture of `size`: a centred square with a margin.
    static func cardRect(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height) * 0.9
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// Draws the card and the route in a context with y pointing up.
    public func draw(in context: CGContext, size: CGSize) {
        let card = Self.cardRect(in: size)
        let radius = card.width * 0.12
        // CGPath takes an optional pointer to a transform; there is none here.
        let outline = unsafe CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addPath(outline)
        context.setFillColor(Self.cardColor)
        context.fillPath()
        context.addPath(outline)
        context.setStrokeColor(Self.cardEdgeColor)
        context.setLineWidth(max(1, card.width / 128))
        context.strokePath()

        // The route keeps clear of the card's edge.
        let inset = card.width * 0.14
        let area = card.insetBy(dx: inset, dy: inset)
        context.translateBy(x: area.minX, y: area.minY)
        route.draw(in: context, size: area.size, lineScale: Self.lineScale)
        context.restoreGState()
    }

    /// Twice as thick as in a preview, so the line still shows in a small icon.
    static let lineScale: CGFloat = 2

    /// A light card, so the orange line reads in a light and a dark Finder.
    static let cardColor = CGColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)
    static let cardEdgeColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18)
}
