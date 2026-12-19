import SwiftUI

/// Non-modal strip shown while outdated runs are upgraded in the background
/// after an update. The window stays usable; each run's list row updates
/// when its upgrade is saved.
struct LibraryUpgradeStrip: View {
    let progress: LibraryUpgradeProgress

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                .frame(width: 120)
                .accessibilityHidden(true)
            Text("Updating runs: \(progress.completed) of \(progress.total)…")
                .font(.callout)
                .monospacedDigit()
            Spacer()
        }
        .padding(10)
        .background(.bar)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 2, y: 1)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Updating runs: \(progress.completed) of \(progress.total)")
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
