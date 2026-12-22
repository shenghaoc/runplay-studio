import SwiftUI

/// The Settings window: one tab per pane.
struct SettingsView: View {
    let appState: AppState
    /// Stored, so another window can choose the pane before it opens Settings.
    @AppStorage(SettingsPane.defaultsKey) private var pane = SettingsPane.elevation

    var body: some View {
        TabView(selection: $pane) {
            Tab("Elevation", systemImage: "mountain.2", value: SettingsPane.elevation) {
                ElevationSettingsView(appState: appState, elevation: appState.elevationCorrection)
            }
            Tab("Heart Rate", systemImage: "heart", value: SettingsPane.heartRate) {
                HeartRateSettingsView()
            }
        }
        .frame(minWidth: 480, minHeight: 520)
    }
}
