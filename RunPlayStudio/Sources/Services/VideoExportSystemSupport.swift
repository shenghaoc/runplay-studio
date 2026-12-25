import AppKit
import Foundation
import UserNotifications

/// How a video export ended, for the notice the system shows.
enum VideoExportNotice: Equatable, Sendable {
    case finished(workoutName: String)
    case failed(workoutName: String, message: String)

    var title: String {
        switch self {
        case .finished: studioLocalized("Route replay video is ready")
        case .failed: studioLocalized("Route replay export failed")
        }
    }

    var body: String {
        switch self {
        case .finished(let workoutName): studioLocalized("\(workoutName): open RunPlay Studio to save or share it.")
        case .failed(let workoutName, let message): "\(workoutName): \(message)"
        }
    }
}

/// What a video export asks of the system, so that tests ask for nothing.
///
/// An export takes minutes. While it runs, macOS must not put the app into
/// App Nap or the Mac to sleep; when it ends behind another app, the user
/// should hear of it.
@MainActor
protocol VideoExportSystemSupport {
    /// Starts an activity that keeps App Nap and idle sleep away. The caller
    /// ends exactly the token it gets.
    func beginExportActivity() -> any NSObjectProtocol
    func endExportActivity(_ token: any NSObjectProtocol)
    /// Asks for permission to show notifications if the user has never been
    /// asked. It returns without waiting for the answer.
    func askForNotificationPermissionOnce()
    /// Whether the app is the one the user is working in.
    var isAppActive: Bool { get }
    /// Shows the notice if the user allowed notifications. A refusal makes
    /// this do nothing.
    func post(_ notice: VideoExportNotice) async
}

/// No activity, no question and no notice: what tests and previews use.
struct NoVideoExportSystemSupport: VideoExportSystemSupport {
    func beginExportActivity() -> any NSObjectProtocol { NSObject() }
    func endExportActivity(_ token: any NSObjectProtocol) {}
    func askForNotificationPermissionOnce() {}
    var isAppActive: Bool { true }
    func post(_ notice: VideoExportNotice) async {}
}

/// `ProcessInfo` activities and local notifications of `UserNotifications`.
struct SystemVideoExportSupport: VideoExportSystemSupport {
    /// One identifier, so a newer notice replaces the one before it.
    static let notificationIdentifier = "video-export"

    func beginExportActivity() -> any NSObjectProtocol {
        // `.userInitiated` keeps App Nap and sudden termination away and
        // includes `.idleSystemSleepDisabled`. The display may still sleep.
        ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Route replay video export" // l10n-exempt: a diagnostic string for pmset, not shown in the app
        )
    }

    func endExportActivity(_ token: any NSObjectProtocol) {
        ProcessInfo.processInfo.endActivity(token)
    }

    func askForNotificationPermissionOnce() {
        Task(name: "askForNotificationPermission") {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            // The answer changes nothing here: `post` reads the setting.
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    var isAppActive: Bool { NSApplication.shared.isActive }

    func post(_ notice: VideoExportNotice) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil)
        try? await center.add(request)
    }
}
