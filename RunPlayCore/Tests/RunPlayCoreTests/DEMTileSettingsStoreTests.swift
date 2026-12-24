import Foundation
import Testing
@testable import RunPlayCore

@Suite final class DEMTileSettingsStoreTests {
    private let rootURL: URL

    init() {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DEMTileSettingsStoreTests-\(UUID().uuidString)")
    }

    deinit {
        try? FileManager.default.removeItem(at: rootURL)
    }

    private let folder = DEMTileFolder(
        id: UUID(uuidString: "3C1E9A57-2B7D-4E0F-9C44-8A1D2E3F4B5C")!,
        displayName: "Terrarium z12–z14",
        bookmark: Data([0x62, 0x6F, 0x6F, 0x6B, 0x00, 0xFF]),
        availableZooms: [12, 13, 14],
        zoom: 13,
        tileSize: 256
    )

    @Test func testFirstRunHasNoFolderAndCorrectsNothing() {
        let store = FileDEMTileSettingsStore(rootURL: rootURL)
        #expect(store.load() == .missing)

        let settings = store.loadOrDefault()
        #expect(settings.folder == nil)
        #expect(settings.correctsNewImports, "on by default once a folder is chosen")
        #expect(!settings.correctsImports, "but nothing to correct with yet")
        #expect(settings.tileSet == nil)
    }

    @Test func testSettingsRoundTripInTheLibraryFolder() throws {
        let store = FileDEMTileSettingsStore(rootURL: rootURL)
        let settings = DEMTileSettings(folder: folder, correctsNewImports: false)
        try store.save(settings)

        #expect(store.load() == .loaded(settings))
        #expect(FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("dem-tiles.json").path))
        #expect(settings.tileSet == DEMTileSetIdentity(folderID: folder.id, zoom: 13, tileSize: 256))
        #expect(!settings.correctsImports)
        #expect(DEMTileSettings(folder: folder).correctsImports)
    }

    @Test func testFileRecordsNoPath() throws {
        let store = FileDEMTileSettingsStore(rootURL: rootURL)
        try store.save(DEMTileSettings(folder: folder))
        let data = try Data(contentsOf: rootURL.appendingPathComponent("dem-tiles.json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        let folderObject = try #require(object["folder"] as? [String: Any])
        #expect(
            Set(folderObject.keys) == ["id", "displayName", "bookmark", "availableZooms", "zoom", "tileSize"],
            "the folder is reopened from its bookmark; no path is stored"
        )
    }

    @Test func testDamagedFileLoadsAsDefaults() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: rootURL.appendingPathComponent("dem-tiles.json"))
        let store = FileDEMTileSettingsStore(rootURL: rootURL)

        #expect(store.load() == .corrupt)
        #expect(store.loadOrDefault() == DEMTileSettings())
    }

    @Test func testDefaultZoomIsTheFinestUpToFourteen() {
        #expect(DEMTileFolder.defaultZoom(from: [10, 12, 13, 14, 15, 16]) == 14, "fourteen present, fifteen above it")
        #expect(DEMTileFolder.defaultZoom(from: [9, 11]) == 11, "only coarser zooms: the finest of them")
        #expect(DEMTileFolder.defaultZoom(from: [15, 17]) == 15, "only finer zooms: the coarsest of them")
        #expect(DEMTileFolder.defaultZoom(from: []) == nil, "no zoom")
    }

}
