import Foundation

/// Tells macOS that the app does long work, so that tests tell it nothing.
@MainActor
protocol SystemActivities {
    /// Starts an activity that keeps App Nap and idle sleep away. The caller
    /// ends exactly the token it gets.
    func beginActivity(reason: String) -> any NSObjectProtocol
    func endActivity(_ token: any NSObjectProtocol)
}

/// No activity: what tests and previews use.
struct NoSystemActivities: SystemActivities {
    func beginActivity(reason: String) -> any NSObjectProtocol { NSObject() }
    func endActivity(_ token: any NSObjectProtocol) {}
}

struct ProcessInfoActivities: SystemActivities {
    func beginActivity(reason: String) -> any NSObjectProtocol {
        // `.userInitiated` keeps App Nap and sudden termination away and
        // includes `.idleSystemSleepDisabled`. The display may still sleep.
        ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
    }

    func endActivity(_ token: any NSObjectProtocol) {
        ProcessInfo.processInfo.endActivity(token)
    }
}
