import RunPlayCore
import SwiftUI

/// Draws the text of Route Replay frames and posters with SwiftUI.
///
/// RunPlayCore has no UI: it composites these images over the map and draws
/// the marker and the progress bar itself. A panel is rendered again only when
/// what it shows changes. Sizes are pixels of the 1920×1080 video, so the
/// poster is drawn at that size too and the sheet scales it down.
@MainActor
final class VideoPanelRenderer: WorkoutVideoPanelRendering {
    private lazy var header = PanelImage(VideoHeaderPanel())
    private lazy var metrics = PanelImage(VideoMetricsPanel())
    private lazy var footer = PanelImage(VideoFooterRow())

    /// An exporter is made off the main actor too; the panels are made on first use.
    nonisolated init() {}

    func panels(for frame: WorkoutVideoFrameModel, frameSize: CGSize) throws -> WorkoutVideoPanels {
        let style = VideoPanelStyle(appearance: frame.appearance, locale: frame.locale)
        let rows = frame.metricRows
        return WorkoutVideoPanels(
            header: try header.image(of: VideoHeaderPanel(
                title: frame.workoutTitle,
                date: frame.workoutDateText,
                width: min(frameSize.width * 0.55, 720),
                style: style
            )),
            metrics: try metrics.image(
                of: VideoMetricsPanel(labels: rows.map(\.label), values: rows.map(\.value), style: style),
                maxWidth: max(VideoMetricsPanel.minimumWidth, frameSize.width * 0.45)
            ),
            footer: try footer.image(of: VideoFooterRow(
                caption: frame.progressCaption,
                credit: frame.mapCredit,
                width: frameSize.width - 2 * WorkoutVideoFrameRenderer.margin,
                style: style
            ))
        )
    }
}

/// One panel's `ImageRenderer` and the image of what it last drew.
@MainActor
private final class PanelImage<Panel: View & Equatable> {
    private let renderer: ImageRenderer<Panel>
    private var image: CGImage?

    init(_ panel: Panel) {
        renderer = ImageRenderer(content: panel)
        renderer.scale = 1
    }

    func image(of panel: Panel, maxWidth: CGFloat? = nil) throws -> CGImage {
        if let image, renderer.content == panel, renderer.proposedSize.width == maxWidth {
            return image
        }
        // A draw that fails must not leave the old image for the new content.
        image = nil
        renderer.content = panel
        renderer.proposedSize = ProposedViewSize(width: maxWidth, height: nil)
        guard let drawn = renderer.cgImage else {
            // The frame fails: a frame without its footer has no Apple Maps credit.
            throw WorkoutVideoExportError.frameRenderingFailed(
                "Could not draw a video text panel" // l10n-exempt: developer diagnostic, not shown
            )
        }
        image = drawn
        return drawn
    }
}

/// Colours and language of the panels. The colours are fixed per appearance,
/// never the window's.
private struct VideoPanelStyle: Equatable {
    var appearance = PNGSummaryExportAppearance.light
    var locale: Locale?

    private var palette: VideoHUDPalette { VideoHUDPalette(appearance: appearance) }
    var panel: Color { Color(cgColor: palette.panelBackground) }
    var primary: Color { Color(cgColor: palette.primaryText) }
    var secondary: Color { Color(cgColor: palette.secondaryText) }
    /// Han characters shared by Simplified and Traditional Chinese take a
    /// different font per language; SwiftUI's `\.locale` alone does not select it.
    var language: Locale.Language { (locale ?? .current).language }
}

private struct VideoHeaderPanel: View, Equatable {
    var title = ""
    var date = ""
    var width: CGFloat = 0
    var style = VideoPanelStyle()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(style.primary)
            Text(verbatim: date)
                .font(.system(size: 15))
                .foregroundStyle(style.secondary)
        }
        .lineLimit(1)
        .typesettingLanguage(style.language)
        .padding(.horizontal, 16)
        .frame(width: width, height: 78, alignment: .leading)
        .background(style.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct VideoMetricsPanel: View, Equatable {
    static let minimumWidth: CGFloat = 320

    var labels: [String] = []
    var values: [String] = []
    var style = VideoPanelStyle()

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
            ForEach(labels.indices, id: \.self) { row in
                GridRow {
                    Text(verbatim: labels[row])
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(style.secondary)
                        .frame(minWidth: 110, alignment: .leading)
                    Text(verbatim: values[row])
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(style.primary)
                }
                .frame(height: 26)
            }
        }
        .lineLimit(1)
        .typesettingLanguage(style.language)
        .padding(14)
        .frame(minWidth: Self.minimumWidth, alignment: .leading)
        .background(style.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The progress caption and the Apple Maps credit. The credit keeps its full
/// width; a long caption is truncated before it.
private struct VideoFooterRow: View, Equatable {
    var caption = ""
    var credit = ""
    var width: CGFloat = 0
    var style = VideoPanelStyle()

    var body: some View {
        HStack(spacing: 16) {
            Text(verbatim: caption)
                .foregroundStyle(style.primary)
            Spacer(minLength: 0)
            Text(verbatim: credit)
                .foregroundStyle(style.secondary)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(style.panel, in: Capsule())
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .typesettingLanguage(style.language)
        .frame(width: width, height: 22)
    }
}
