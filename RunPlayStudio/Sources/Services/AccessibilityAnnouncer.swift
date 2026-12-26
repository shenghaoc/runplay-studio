import Accessibility
import Foundation

/// Narrow announcement sink for deliberate accessibility status updates.
///
/// Replay ticks, map camera motion, and high-frequency progress must never
/// call this type. Prefer SwiftUI accessibility values on focused controls
/// for continuous state.
protocol AccessibilityAnnouncing: AnyObject {
    func announce(_ message: String, priority: AccessibilityAnnouncementPriority)
}

/// How an announcement treats the speech in progress.
typealias AccessibilityAnnouncementPriority =
    AttributeScopes.AccessibilityAttributes.AnnouncementPriorityAttribute.AnnouncementPriority

/// Announcer that posts to the system accessibility subsystem.
///
/// The app creates exactly one instance at its composition root and passes it
/// in, so duplicate suppression covers the whole process.
final class AccessibilityAnnouncer: AccessibilityAnnouncing {
    /// Last spoken message, exposed for tests and duplicate suppression.
    private(set) var lastAnnouncement: String?
    private var lastAnnouncementDate: Date?
    private let minimumInterval: TimeInterval

    init(minimumInterval: TimeInterval = 0.4) {
        self.minimumInterval = minimumInterval
    }

    func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed == lastAnnouncement,
           let lastAnnouncementDate,
           Date().timeIntervalSince(lastAnnouncementDate) < minimumInterval {
            return
        }
        lastAnnouncement = trimmed
        lastAnnouncementDate = Date()
        AccessibilityNotification.Announcement(Self.announcement(for: trimmed, priority: priority)).post()
    }

    /// The spoken text with its priority. `.default` interrupts the speech in
    /// progress. `.low` waits for it, and is skipped if a newer announcement
    /// starts first.
    static func announcement(
        for message: String,
        priority: AccessibilityAnnouncementPriority
    ) -> AttributedString {
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = priority
        return announcement
    }

    /// Test helper: clear suppression state.
    func reset() {
        lastAnnouncement = nil
        lastAnnouncementDate = nil
    }
}

/// Records announcements without speaking them (unit tests).
final class RecordingAccessibilityAnnouncer: AccessibilityAnnouncing {
    private(set) var messages: [String] = []

    func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        messages.append(trimmed)
    }

    func reset() {
        messages.removeAll()
    }
}

/// Domain events that may produce at most one concise announcement.
enum AccessibilityAnnouncementEvent: Equatable, Sendable {
    case libraryLoaded(count: Int)
    case importCompleted(name: String)
    /// A single-file import whose elevation was DEM-corrected on the way in.
    case importCompletedWithDetail(name: String, detail: String)
    /// Several files opened together have been imported.
    case openedFilesImported(summary: String, hasFailures: Bool)
    case importCancelled
    case importFailed(message: String)
    case exportPreviewReady
    case exportCompleted(name: String)
    case exportFailed(message: String)
    case videoPreviewReady
    case videoPreviewFailed(message: String)
    /// The video is encoded and waits to be saved or shared.
    case videoReadyToSaveOrShare
    case videoExportCompleted(name: String)
    case videoExportFailed(message: String)
    case videoExportCancelled
    case lookAroundReady
    case lookAroundNoImagery
    case lookAroundNoNetwork
    case lookAroundUnavailable
    case heatmapReady(runCount: Int)
    case trendsReady(runCount: Int)
    case recordsReady(runCount: Int)
    case queryResultPublished(count: Int)
    case comparisonEntered
    case comparisonExited
    case usingDistanceAlignment
    case usingRouteAwareAlignment
    case routeAlignmentReady
    case routeAlignmentUnavailable
    case replayPlayed
    case replayPaused
    case replayRestarted
    case replayReachedEnd
    case speedChanged(label: String)
    case tagUpdateCompleted
    case smartCollectionUpdated
    case elevationCorrectionFinished(summary: String)
    /// One run's elevation source changed; the message says how.
    case elevationSourceChanged(message: String)

    /// A failure interrupts the speech in progress; everything else waits.
    var priority: AccessibilityAnnouncementPriority {
        switch self {
        case .importFailed, .exportFailed, .videoPreviewFailed, .videoExportFailed,
             .lookAroundNoNetwork, .lookAroundUnavailable,
             .openedFilesImported(_, hasFailures: true): .default
        default: .low
        }
    }

    var message: String {
        // #lizard forgives(cyclomatic_complexity): an exhaustive mapping from
        // each announcement to its localized message.
        switch self {
        case .libraryLoaded(let count):
            return studioLocalized("Library loaded. \(count) runs.")
        case .importCompleted(let name):
            return studioLocalized("Imported \(name).")
        case .importCompletedWithDetail(let name, let detail):
            return studioLocalized("Imported \(name). \(detail)")
        case .openedFilesImported(let summary, _):
            return summary
        case .importCancelled:
            return studioLocalized("Import cancelled.")
        case .importFailed(let message):
            return studioLocalized("Import failed. \(message)")
        case .exportPreviewReady:
            return studioLocalized("Export preview ready.")
        case .exportCompleted(let name):
            return studioLocalized("Exported \(name).")
        case .exportFailed(let message):
            return studioLocalized("Export failed. \(message)")
        case .videoPreviewReady:
            return studioLocalized("Video preview ready.")
        case .videoPreviewFailed(let message):
            return studioLocalized("Video preview failed. \(message)")
        case .videoReadyToSaveOrShare:
            return studioLocalized("Video ready to save or share.")
        case .videoExportCompleted(let name):
            return studioLocalized("Video exported \(name).")
        case .videoExportFailed(let message):
            return studioLocalized("Video export failed. \(message)")
        case .videoExportCancelled:
            return studioLocalized("Video export cancelled.")
        case .lookAroundReady:
            return studioLocalized("Look Around imagery loaded.")
        case .lookAroundNoImagery:
            return studioLocalized("No Look Around imagery here.")
        case .lookAroundNoNetwork:
            return studioLocalized("Look Around needs a network connection.")
        case .lookAroundUnavailable:
            return studioLocalized("Look Around is unavailable.")
        case .heatmapReady(let runCount):
            return studioLocalized("Heatmap ready. \(runCount) runs included.")
        case .trendsReady(let runCount):
            return studioLocalized("Trends ready. \(runCount) runs included.")
        case .recordsReady(let runCount):
            return studioLocalized("Personal records ready. \(runCount) runs included.")
        case .queryResultPublished(let count):
            if count == 0 { return studioLocalized("No runs match the current search or filters.") }
            return studioLocalized("\(count) runs.")
        case .comparisonEntered:
            return studioLocalized("Entered comparison.")
        case .comparisonExited:
            return studioLocalized("Ended comparison.")
        case .usingDistanceAlignment:
            return studioLocalized("Using Distance alignment.")
        case .usingRouteAwareAlignment:
            return studioLocalized("Using Route-Aware alignment.")
        case .routeAlignmentReady:
            return studioLocalized("Route alignment ready.")
        case .routeAlignmentUnavailable:
            return studioLocalized("Route alignment unavailable.")
        case .replayPlayed:
            return studioLocalized("Replay playing.")
        case .replayPaused:
            return studioLocalized("Replay paused.")
        case .replayRestarted:
            return studioLocalized("Replay restarted.")
        case .replayReachedEnd:
            return studioLocalized("Replay finished.")
        case .speedChanged(let label):
            return studioLocalized("Replay speed \(label).")
        case .tagUpdateCompleted:
            return studioLocalized("Tags updated.")
        case .smartCollectionUpdated:
            return studioLocalized("Smart collection updated.")
        case .elevationCorrectionFinished(let summary):
            return studioLocalized("Elevation correction finished. \(summary)")
        case .elevationSourceChanged(let message):
            return message
        }
    }
}

/// Policy helper that maps events to announcements without spamming.
final class AccessibilityAnnouncementPolicy {
    private let announcer: any AccessibilityAnnouncing
    private var lastQueryAnnouncementKey: String?

    init(announcer: any AccessibilityAnnouncing) {
        self.announcer = announcer
    }

    func handle(_ event: AccessibilityAnnouncementEvent) {
        if case .libraryLoaded(let count) = event {
            // Suppress the immediate identical query publication that follows
            // initial library loading.
            lastQueryAnnouncementKey = "query:\(count)"
        } else if case .queryResultPublished(let count) = event {
            let key = "query:\(count)"
            if key == lastQueryAnnouncementKey { return }
            lastQueryAnnouncementKey = key
        }
        announcer.announce(event.message, priority: event.priority)
    }

    /// Replay timer ticks must never announce.
    static func shouldAnnounceReplayTick() -> Bool { false }

    /// Continuous progress percentage updates must never announce.
    static func shouldAnnounceProgressPercent() -> Bool { false }
}
