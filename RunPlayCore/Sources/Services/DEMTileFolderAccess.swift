import Foundation

/// The chosen DEM tile folder, opened from its bookmark.
///
/// The app has no App Sandbox (see docs/rulings.md), so the bookmark is a
/// plain one. It still finds a folder that moved: the folder then opens, and
/// `refreshedBookmark` carries fresh bookmark data for the caller to save
/// into the settings.
public struct DEMTileFolderAccess: Sendable {
    public let directory: TerrariumTileDirectory
    /// New bookmark data when the stored bookmark was stale; `nil` otherwise.
    public let refreshedBookmark: Data?

    /// Throws when the bookmark does not resolve to a folder. Resolution
    /// never shows UI and never mounts a volume: a volume the user ejected
    /// stays ejected.
    public init(folder: DEMTileFolder) throws {
        var stale = false
        let url = try URL(
            resolvingBookmarkData: folder.bookmark,
            options: [.withoutUI, .withoutMounting],
            bookmarkDataIsStale: &stale
        )
        refreshedBookmark = stale ? try? url.bookmarkData() : nil
        directory = TerrariumTileDirectory(rootURL: url, tileSet: folder.tileSet)
    }

    /// Scans a folder the user just chose and describes it for the settings,
    /// with a bookmark to reopen it. The zoom is the default zoom when its
    /// tiles decode, else the next zoom in the same order of preference;
    /// `nil` when no zoom holds a decodable Terrarium tile.
    public static func describeFolder(
        at url: URL,
        id: UUID = UUID()
    ) throws -> DEMTileFolder? {
        let zooms = TerrariumTileDirectory.availableZooms(in: url)
        let limit = DEMTileFolder.preferredMaximumZoom
        let preference = zooms.filter { $0 <= limit }.sorted(by: >) + zooms.filter { $0 > limit }.sorted()
        for zoom in preference {
            guard let tileSize = TerrariumTileDirectory.tileSize(in: url, zoom: zoom) else { continue }
            return DEMTileFolder(
                id: id,
                displayName: url.lastPathComponent,
                bookmark: try url.bookmarkData(),
                availableZooms: zooms,
                zoom: zoom,
                tileSize: tileSize
            )
        }
        return nil
    }
}
