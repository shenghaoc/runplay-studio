import Foundation

/// The DEM tile folder the user chose and how it is used. Local-only: RunPlay
/// Studio reads tiles the user downloaded and never downloads any itself.
public struct DEMTileSettings: Hashable, Sendable {
    /// The chosen folder, or `nil` before the user chooses one.
    public var folder: DEMTileFolder?
    /// Correct each new import's elevation as it is imported. Has no effect
    /// without a folder; correcting the existing library is always an explicit
    /// action.
    public var correctsNewImports: Bool

    public init(folder: DEMTileFolder? = nil, correctsNewImports: Bool = true) {
        self.folder = folder
        self.correctsNewImports = correctsNewImports
    }

    /// The tile set corrections read now; `nil` without a folder.
    public var tileSet: DEMTileSetIdentity? {
        folder?.tileSet
    }

    /// Whether a new import should be corrected as it is imported.
    public var correctsImports: Bool {
        correctsNewImports && folder != nil
    }
}

/// A folder of `z/x/y` DEM tiles the user chose.
public struct DEMTileFolder: Hashable, Sendable {
    /// Minted each time the user chooses a folder, so corrections made from an
    /// earlier choice read as stale; never a path.
    public var id: UUID
    /// The folder's name, for display only.
    public var displayName: String
    /// Opaque platform data that reopens the folder across launches.
    public var bookmark: Data
    /// Zoom levels the folder held when it was scanned, ascending.
    public var availableZooms: [Int]
    /// The zoom corrections read.
    public var zoom: Int
    /// Tile width and height in pixels at `zoom`.
    public var tileSize: Int

    public init(
        id: UUID = UUID(),
        displayName: String,
        bookmark: Data,
        availableZooms: [Int],
        zoom: Int,
        tileSize: Int
    ) {
        self.id = id
        self.displayName = displayName
        self.bookmark = bookmark
        self.availableZooms = availableZooms
        self.zoom = zoom
        self.tileSize = tileSize
    }

    public var tileSet: DEMTileSetIdentity {
        DEMTileSetIdentity(folderID: id, zoom: zoom, tileSize: tileSize)
    }

    /// Finest zoom a folder is read at by default. 256-pixel tiles resolve
    /// about 10 m at zoom 14 (less toward the poles), as fine as common
    /// elevation sources get, so a finer zoom mostly multiplies the tiles a
    /// route needs.
    public static let preferredMaximumZoom = 14

    /// The zoom a newly chosen folder is read at: its finest zoom up to
    /// `preferredMaximumZoom`, else its coarsest; `nil` for a folder without
    /// tiles.
    public static func defaultZoom(from availableZooms: [Int]) -> Int? {
        availableZooms.filter { $0 <= preferredMaximumZoom }.max() ?? availableZooms.min()
    }
}

extension DEMTileFolder: Codable {}

extension DEMTileSettings: Codable {}
