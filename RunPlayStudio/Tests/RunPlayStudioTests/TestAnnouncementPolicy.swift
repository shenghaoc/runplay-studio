@testable import RunPlayStudio

@MainActor
extension AccessibilityAnnouncementPolicy {
    /// A policy over a recording announcer, for tests that do not assert
    /// announcements. Tests never speak through AppKit.
    static func silent() -> AccessibilityAnnouncementPolicy {
        AccessibilityAnnouncementPolicy(announcer: RecordingAccessibilityAnnouncer())
    }
}
