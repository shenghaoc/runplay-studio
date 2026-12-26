@testable import RunPlayStudio

extension AppState {
    /// Dismiss the error alert and let it close, as the window does.
    func closeErrorAlert() {
        showingError = false
        showNextError()
    }
}
