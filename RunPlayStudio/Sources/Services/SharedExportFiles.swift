import CoreTransferable
import Foundation
import Synchronization
import UniformTypeIdentifiers

// Each suggested file name is without its extension. The receiver adds the one
// of the content type, and Finder adds it also when the name has it already.

/// The summary card as `ShareLink` shares it and as a drag hands it over: the bytes that saving writes,
/// under the filename that the save panel suggests.
nonisolated struct SharedSummaryCard: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName { ($0.filename as NSString).deletingPathExtension }
    }
}

/// The finished replay video as `ShareLink` shares it: the file that saving
/// copies, under its own name.
nonisolated struct SharedReplayVideo: Transferable {
    let video: TemporaryReplayVideo

    static var transferRepresentation: some TransferRepresentation {
        // The system calls this when the share menu opens, before the user
        // picks a destination, and the receiving app reads the file later.
        FileRepresentation(exportedContentType: .mpeg4Movie) { item in
            SentTransferredFile(item.video.offeredURL())
        }
        .suggestedFileName { $0.video.suggestedName }
    }
}

/// The finished replay video as a drag hands it over.
///
/// It adds the file's URL to what the share menu gets, because Finder on macOS
/// did not take a drop of a file representation alone (Apple developer forums,
/// thread 708794). It is its own type, so the share menu stays as it is.
nonisolated struct DraggedReplayVideo: Transferable {
    let video: TemporaryReplayVideo

    static var transferRepresentation: some TransferRepresentation {
        // Not a proxy for `SharedReplayVideo`: Core Transferable stops the app
        // when a proxied type suggests a file name.
        FileRepresentation(exportedContentType: .mpeg4Movie) { SentTransferredFile($0.video.offeredURL()) }
            .suggestedFileName { $0.video.suggestedName }
        ProxyRepresentation { $0.video.offeredURL() }
    }
}

/// A finished replay video in its own folder under the temporary directory.
///
/// A video that was never shared or dragged out is removed as soon as the sheet
/// has no more use for it. A video that was offered stays, because no API says
/// when the receiving app has finished reading it; `removeStale` removes it
/// later.
nonisolated final class TemporaryReplayVideo: Sendable {
    static let folderPrefix = "RunPlayStudio-Video-"
    /// How long a video stays after it was last offered for sharing.
    static let sharedLifetime: TimeInterval = 60 * 60

    let url: URL
    private let offeredForSharing = Mutex(false)

    init(url: URL) {
        self.url = url
    }

    var folder: URL { url.deletingLastPathComponent() }

    /// The file name for a receiver, which adds the extension.
    var suggestedName: String { url.deletingPathExtension().lastPathComponent }

    var wasOfferedForSharing: Bool {
        offeredForSharing.withLock { $0 }
    }

    /// A new, not yet created, folder for one video.
    static func newFolder(in root: URL) -> URL {
        root.appendingPathComponent("\(folderPrefix)\(UUID().uuidString)", isDirectory: true)
    }

    /// Keeps the video past `discard`, and starts its lifetime again.
    func markOfferedForSharing() {
        offeredForSharing.withLock { $0 = true }
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: folder.path
        )
    }

    /// The file for another app, which keeps it on disk.
    func offeredURL() -> URL {
        markOfferedForSharing()
        return url
    }

    /// Removes the video now, unless it was offered for sharing.
    func discard() {
        guard !wasOfferedForSharing else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes the video folders in `root` that were last changed more than
    /// `sharedLifetime` ago: shared videos, and any that a crash left behind.
    static func removeStale(in root: URL, now: Date = Date()) {
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let cutoff = now.addingTimeInterval(-sharedLifetime)
        for folder in contents where folder.lastPathComponent.hasPrefix(folderPrefix) {
            let values = try? folder.resourceValues(forKeys: [.contentModificationDateKey])
            guard let modified = values?.contentModificationDate, modified < cutoff else { continue }
            try? fileManager.removeItem(at: folder)
        }
    }
}
