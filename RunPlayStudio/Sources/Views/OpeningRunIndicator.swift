import SwiftUI

/// Names the wait while a run is read from the library. A read that ends
/// within a moment shows nothing, so quick selections do not flicker.
struct OpeningRunIndicator: View {
    let workoutID: UUID?
    @State private var isShown = false

    private static let delay = Duration.milliseconds(300)

    var body: some View {
        ZStack {
            if isShown, workoutID != nil {
                ProgressView("Opening run…")
                    .padding(AppDesign.Spacing.large)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppDesign.Radius.large))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Opening run")
            }
        }
        .allowsHitTesting(false)
        .task(id: workoutID) {
            isShown = false
            guard workoutID != nil, (try? await Task.sleep(for: Self.delay)) != nil else { return }
            isShown = true
        }
    }
}

/// The opening indicator of the whole workspace.
///
/// It is mounted over every workspace, so it is on screen while a run is read
/// to be selected and while one is read to be compared: the Compare workspace
/// itself does not exist yet during the first read of a comparison.
struct WorkspaceOpeningRunIndicator: View {
    @ObservedObject var appState: AppState
    @ObservedObject var comparison: ComparisonViewModel

    var body: some View {
        OpeningRunIndicator(workoutID: Self.openingRunID(selection: appState, comparison: comparison))
    }

    /// The run being read: the next selection, else the next compared run.
    static func openingRunID(selection: AppState, comparison: ComparisonViewModel) -> UUID? {
        selection.openingWorkoutID ?? comparison.openingWorkoutID
    }
}
