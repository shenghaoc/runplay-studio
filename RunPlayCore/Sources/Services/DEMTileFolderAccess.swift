import Foundation
import Synchronization

/// Creates and resolves security-scoped bookmarks for user-chosen folders
/// such as the DEM tile folder.
///
/// The app currently ships without App Sandbox, where these APIs are
/// functional no-ops that still round-trip correctly; they become load
/// bearing the moment sandbox entitlements land (planned follow-up). Using
/// them now means persistence already survives that switch unchanged.
///
/// Bookmark resolution is *stale-tolerant*: a bookmark whose target moved
/// (volume renamed, folder relocated) is re-resolved against the live
/// filesystem, and `ResolvedFolder` reports the current path so callers can
/// update their display without re-prompting. Following a moved folder is
/// intended. Resolution never shows UI and never mounts a volume.
public struct SecurityScopedBookmarkStore: Sendable {

    public struct ResolvedFolder: Equatable, Sendable {
        public let url: URL
        /// True when resolution needed a stale-bookmark round-trip; callers
        /// may persist the fresh bookmark data.
        public let wasStale: Bool

        public init(url: URL, wasStale: Bool) {
            self.url = url
            self.wasStale = wasStale
        }
    }

    public enum BookmarkError: Error, Equatable, Sendable {
        /// Bookmark creation failed (folder vanished, sandbox refused).
        case creationFailed
        /// Bookmark data could not be resolved to a folder URL.
        case resolutionFailed
    }

    public init() {}

    /// Create a security-scoped bookmark for `folderURL`.
    ///
    /// Throws `creationFailed` when the system cannot produce bookmark data.
    public func createBookmark(for folderURL: URL) throws -> Data {
        do {
            #if os(macOS)
            let options: URL.BookmarkCreationOptions = [.withSecurityScope]
            #else
            let options: URL.BookmarkCreationOptions = []
            #endif
            return try folderURL.bookmarkData(
                options: options,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw BookmarkError.creationFailed
        }
    }

    /// Resolve bookmark data back to a folder URL.
    ///
    /// Uses stale-tolerant resolution: when the system reports the bookmark
    /// stale, the returned URL still points at the current target and
    /// `wasStale` is true so the caller can persist the refreshed bookmark.
    public func resolve(_ bookmarkData: Data) throws -> ResolvedFolder {
        var stale = false
        let url: URL
        do {
            #if os(macOS)
            let options: URL.BookmarkResolutionOptions = [
                .withSecurityScope, .withoutUI, .withoutMounting
            ]
            #else
            let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
            #endif
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                // Never prompt and never mount: a volume the user ejected
                // stays ejected and the folder reports as unavailable (#181).
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        } catch {
            throw BookmarkError.resolutionFailed
        }
        return ResolvedFolder(url: url, wasStale: stale)
    }

    /// Begin accessing a resolved folder's security scope.
    ///
    /// Returns an opaque handle that stops access on release, matching the
    /// repo's `SecurityScopedURL` lifetime convention: scope is held for the
    /// whole time the folder is in use, not per operation.
    public func beginAccess(to folderURL: URL) -> ScopedAccess? {
        guard folderURL.startAccessingSecurityScopedResource() else {
            return nil
        }
        return ScopedAccess(folderURL: folderURL)
    }

    /// Holds one folder's security scope until released.
    public final class ScopedAccess: Sendable {
        private let folderURL: URL
        private let released = Mutex(false)

        fileprivate init(folderURL: URL) {
            self.folderURL = folderURL
        }

        deinit {
            stop()
        }

        public func stop() {
            let shouldStop = released.withLock { released in
                guard !released else { return false }
                released = true
                return true
            }
            if shouldStop {
                folderURL.stopAccessingSecurityScopedResource()
            }
        }
    }
}

/// The chosen DEM tile folder, opened: its bookmark resolved, its security
/// scope held, and its tiles readable for as long as this value lives.
///
/// Resolution is stale-tolerant: a folder that moved still opens, and
/// `refreshedBookmark` carries fresh bookmark data for the caller to save
/// into the settings.
public final class DEMTileFolderAccess: Sendable {
    public let directory: TerrariumTileDirectory
    /// New bookmark data when the stored bookmark was stale; `nil` otherwise.
    public let refreshedBookmark: Data?
    private let scope: SecurityScopedBookmarkStore.ScopedAccess?

    public init(
        folder: DEMTileFolder,
        bookmarks: SecurityScopedBookmarkStore = SecurityScopedBookmarkStore()
    ) throws {
        let resolved = try bookmarks.resolve(folder.bookmark)
        // Outside App Sandbox no scope is needed and `beginAccess` may
        // decline; the folder is still readable.
        scope = bookmarks.beginAccess(to: resolved.url)
        refreshedBookmark = resolved.wasStale ? try? bookmarks.createBookmark(for: resolved.url) : nil
        directory = TerrariumTileDirectory(rootURL: resolved.url, tileSet: folder.tileSet)
    }

    deinit {
        scope?.stop()
    }

    /// Scans a folder the user just chose and describes it for the settings,
    /// with a bookmark to reopen it. The zoom is the default zoom when its
    /// tiles decode, else the next zoom in the same order of preference;
    /// `nil` when no zoom holds a decodable Terrarium tile.
    public static func describeFolder(
        at url: URL,
        id: UUID = UUID(),
        bookmarks: SecurityScopedBookmarkStore = SecurityScopedBookmarkStore()
    ) throws -> DEMTileFolder? {
        let zooms = TerrariumTileDirectory.availableZooms(in: url)
        let limit = DEMTileFolder.preferredMaximumZoom
        let preference = zooms.filter { $0 <= limit }.sorted(by: >) + zooms.filter { $0 > limit }.sorted()
        for zoom in preference {
            guard let tileSize = TerrariumTileDirectory.tileSize(in: url, zoom: zoom) else { continue }
            return DEMTileFolder(
                id: id,
                displayName: url.lastPathComponent,
                bookmark: try bookmarks.createBookmark(for: url),
                availableZooms: zooms,
                zoom: zoom,
                tileSize: tileSize
            )
        }
        return nil
    }
}
