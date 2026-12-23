import Foundation

/// Loads and saves the DEM tile settings: the two operations the app uses.
public protocol DEMTileSettingsStoring: Sendable {
    /// The saved settings, or the default settings when none can be read.
    func loadOrDefault() -> DEMTileSettings
    /// Persist the settings.
    func save(_ settings: DEMTileSettings) throws
}

/// File-backed persistence for the DEM tile settings.
///
/// Layout on disk: `<library-root>/dem-tiles.json`, beside the library
/// manifest. Writes are atomic, and a missing or undecodable file loads as the
/// default settings (no folder), so damaged settings never block the library
/// or an import. The store holds only its URL; each operation uses the
/// thread-safe default `FileManager`, so its `Sendable` conformance is checked.
public struct FileDEMTileSettingsStore: DEMTileSettingsStoring {
    public enum LoadOutcome: Equatable, Sendable {
        case loaded(DEMTileSettings)
        /// No settings file exists yet.
        case missing
        /// A file exists but could not be decoded; callers fall back to the
        /// default settings and may overwrite the file on the next save.
        case corrupt
    }

    private let settingsURL: URL

    public init(rootURL: URL) {
        self.settingsURL = rootURL.appendingPathComponent("dem-tiles.json")
    }

    public func load() -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            return .missing
        }
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(DEMTileSettings.self, from: data)
        else {
            return .corrupt
        }
        return .loaded(settings)
    }

    public func loadOrDefault() -> DEMTileSettings {
        if case .loaded(let settings) = load() {
            return settings
        }
        return DEMTileSettings()
    }

    /// Persist the settings atomically, creating the root directory if needed.
    public func save(_ settings: DEMTileSettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: settingsURL, options: .atomic)
    }
}
