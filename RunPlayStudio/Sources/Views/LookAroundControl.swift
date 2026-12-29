import MapKit
import SwiftUI

/// The Look Around button of the Overview map, and the panel with its answer.
struct LookAroundControl: View {
    let model: LookAroundModel<MKLookAroundScene>
    /// Asks for the scene at the replay position of this moment.
    let look: () -> Void

    nonisolated static let symbolName = "binoculars"
    nonisolated static let panelSize = CGSize(width: 340, height: 220)

    var body: some View {
        VStack(alignment: .trailing, spacing: AppDesign.Spacing.medium) {
            Button(action: look) {
                Label("Look Around", systemImage: Self.symbolName)
                    .font(AppDesign.Typography.compactMetric)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, AppDesign.Spacing.medium)
            .padding(.vertical, AppDesign.Spacing.small)
            .glassEffect(.regular.interactive(), in: Capsule())
            .help("Shows Apple's Look Around imagery at the replay position. This sends the location of that point to Apple.")
            .accessibilityLabel("Look Around")
            .accessibilityHint("Shows Apple's Look Around imagery at the replay position. This sends the location of that point to Apple.")

            if model.isOpen {
                panel
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.placeLabel)
                    .font(AppDesign.Typography.compactMetric)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.close()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Close Look Around")
                .accessibilityLabel("Close Look Around")
            }
            .padding(.horizontal, AppDesign.Spacing.large)
            .padding(.vertical, AppDesign.Spacing.small)

            answer
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Shrinks inside a short map, so the panel is never clipped.
        .frame(maxWidth: Self.panelSize.width, maxHeight: Self.panelSize.height)
        // The glass does not clip the imagery.
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.large))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: AppDesign.Radius.large))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Look Around")
    }

    @ViewBuilder
    private var answer: some View {
        switch model.state {
        case .closed:
            EmptyView()
        case .loading:
            ProgressView("Loading Look Around…")
                .controlSize(.small)
        case .scene(let scene):
            LookAroundPreview(initialScene: scene)
                // A new answer is a new viewer, not a move inside the old one.
                .id(model.requestSerial)
                .accessibilityLabel("Look Around imagery")
        case .noImagery:
            LookAroundNotice(
                title: Text("No Look Around imagery here"),
                detail: Text("Apple has no street-level imagery near this point of the run."),
                systemImage: "binoculars"
            )
        case .noNetwork:
            LookAroundNotice(
                title: Text("No network connection"),
                detail: Text("Look Around imagery comes from Apple over the network."),
                systemImage: "wifi.slash",
                retry: { model.retry() }
            )
        case .unavailable:
            LookAroundNotice(
                title: Text("Look Around is unavailable"),
                detail: Text("Apple's map service did not answer. Try again later."),
                systemImage: "exclamationmark.triangle",
                retry: { model.retry() }
            )
        }
    }
}

/// One state of the panel that has no imagery to show.
private struct LookAroundNotice: View {
    let title: Text
    let detail: Text
    let systemImage: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            title
                .font(AppDesign.Typography.bodySemibold)
            detail
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Try Again", action: retry)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
    }
}
