import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Synchronization

/// A folder of Terrarium PNG DEM tiles laid out `z/x/y.png`, with `y` counted
/// from the north (slippy-map folders, not TMS), read with ImageIO.
///
/// Terrarium stores height in metres across the red, green and blue channels
/// as `(R × 256 + G + B / 256) − 32768`, exact in single precision. Only 8-bit
/// RGB or RGBA PNGs of exactly the tile set's size decode; a present tile in
/// any other form is unreadable, and a pixel that is not fully opaque has no
/// height. The pixels are read in the image's own colour space, so no colour
/// management or gamma touches them. Files are local; nothing is downloaded.
public final class TerrariumTileDirectory: DEMTileSource {
    /// A tile file larger than this is unreadable. Terrarium tiles are well
    /// under a megabyte even at 512 pixels.
    public static let maximumTileFileBytes = 16 << 20

    public let tileSet: DEMTileSetIdentity
    public let rootURL: URL
    private let cache: DecodedTileCache

    /// - Parameter cacheBytes: decoded heights kept between corrections, so a
    ///   library pass over runs in one area decodes each tile once.
    public init(rootURL: URL, tileSet: DEMTileSetIdentity, cacheBytes: Int = 64 << 20) {
        self.rootURL = rootURL
        self.tileSet = tileSet
        self.cache = DecodedTileCache(capacityBytes: cacheBytes)
    }

    public func loadTiles(
        _ keys: [DEMTileKey],
        isCancelled: @Sendable () -> Bool
    ) throws -> DEMTileLoadResult {
        var result = DEMTileLoadResult()
        for key in keys {
            if isCancelled() { throw CancellationError() }
            if let heights = cache.heights(for: key) {
                result.tiles.append(DEMDecodedTile(key: key, heightsMeters: heights))
                continue
            }
            let url = tileURL(for: key)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let heights = Self.readTile(at: url, tileSize: tileSet.tileSize) else {
                result.unreadableTiles.append(key)
                continue
            }
            cache.insert(heights, for: key)
            result.tiles.append(DEMDecodedTile(key: key, heightsMeters: heights))
        }
        return result
    }

    /// `<root>/<zoom>/<x>/<y>.png`, built from integers only.
    func tileURL(for key: DEMTileKey) -> URL {
        rootURL
            .appendingPathComponent(String(tileSet.zoom), isDirectory: true)
            .appendingPathComponent(String(key.x), isDirectory: true)
            .appendingPathComponent("\(key.y).png", isDirectory: false)
    }

    // MARK: - Scanning a chosen folder

    /// Zoom levels the folder has a directory for, ascending: names that are
    /// plain decimal integers in the zoom range that DEM sampling supports.
    public static func availableZooms(in rootURL: URL) -> [Int] {
        integerNames(in: rootURL, as: \.isDirectory)
            .filter { (0...24).contains($0) }
            .sorted()
    }

    /// The tile size at `zoom`, from the first of up to `probeLimit` tiles that
    /// decodes as a square Terrarium tile whose side is a power of two;
    /// `nil` when none does. Buffered 260- and 516-pixel Terrarium variants
    /// overlap their neighbours by two pixels on each edge, so reading them
    /// as a plain grid would misplace every height; they never qualify.
    public static func tileSize(in rootURL: URL, zoom: Int, probeLimit: Int = 8) -> Int? {
        let zoomURL = rootURL.appendingPathComponent(String(zoom), isDirectory: true)
        var probed = 0
        for x in integerNames(in: zoomURL, as: \.isDirectory).sorted() {
            let columnURL = zoomURL.appendingPathComponent(String(x), isDirectory: true)
            for y in pngTileRows(in: columnURL).sorted() {
                guard probed < probeLimit else { return nil }
                probed += 1
                let url = columnURL.appendingPathComponent("\(y).png", isDirectory: false)
                if let size = squareSize(ofImageAt: url), readTile(at: url, tileSize: size) != nil {
                    return size
                }
            }
        }
        return nil
    }

    private static func integerNames(in directory: URL, as kind: KeyPath<URLResourceValues, Bool?>) -> [Int] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?[keyPath: kind] == true else { return nil }
            return canonicalInteger(url.lastPathComponent)
        }
    }

    private static func pngTileRows(in columnURL: URL) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: columnURL.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".png") else { return nil }
            return canonicalInteger(String(name.dropLast(4)))
        }
    }

    /// A non-negative decimal integer written the one way `String(Int)` would.
    static func canonicalInteger(_ name: String) -> Int? {
        guard let value = Int(name), value >= 0, String(value) == name else { return nil }
        return value
    }

    private static func squareSize(ofImageAt url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width == height,
              (2...4_096).contains(width),
              width & (width - 1) == 0
        else {
            return nil
        }
        return width
    }

    // MARK: - Decoding

    static func readTile(at url: URL, tileSize: Int) -> [Float]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= maximumTileFileBytes
        else {
            return nil
        }
        return decodeTerrarium(data, tileSize: tileSize)
    }

    static func decodeTerrarium(_ data: Data, tileSize: Int) -> [Float]? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              (CGImageSourceGetType(source) as String?) == "public.png",
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == tileSize,
              image.height == tileSize,
              image.bitsPerComponent == 8,
              let colorSpace = image.colorSpace,
              colorSpace.model == .rgb,
              var format = unsafe vImage_CGImageFormat(
                  bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
              ),
              let pixels = try? unsafe vImage.PixelBuffer(
                  cgImage: image, cgImageFormat: &format, pixelFormat: vImage.Interleaved8x4.self
              )
        else {
            return nil
        }

        let bytes = pixels.array
        return stride(from: 0, to: bytes.count, by: 4).map { pixel in
            guard bytes[pixel + 3] == 255 else { return .nan }
            // Every step is exact in Float: at most 16 integer and 8
            // fractional bits.
            let whole = Float(bytes[pixel]) * 256 + Float(bytes[pixel + 1])
            return whole + Float(bytes[pixel + 2]) / 256 - 32_768
        }
    }
}

/// Decoded tiles, least recently used evicted first once over capacity.
final class DecodedTileCache: Sendable {
    private struct State {
        var entries: [DEMTileKey: (heights: [Float], lastUse: UInt64)] = [:]
        var clock: UInt64 = 0
        var storedBytes = 0
    }

    private let capacityBytes: Int
    private let state = Mutex(State())

    init(capacityBytes: Int) {
        self.capacityBytes = max(0, capacityBytes)
    }

    var count: Int {
        state.withLock { $0.entries.count }
    }

    func heights(for key: DEMTileKey) -> [Float]? {
        state.withLock { state in
            guard let entry = state.entries[key] else { return nil }
            state.clock += 1
            state.entries[key] = (entry.heights, state.clock)
            return entry.heights
        }
    }

    func insert(_ heights: [Float], for key: DEMTileKey) {
        let bytes = heights.count * MemoryLayout<Float>.size
        state.withLock { state in
            guard bytes <= capacityBytes, state.entries[key] == nil else { return }
            while state.storedBytes + bytes > capacityBytes,
                  let oldest = state.entries.min(by: { $0.value.lastUse < $1.value.lastUse }) {
                state.storedBytes -= oldest.value.heights.count * MemoryLayout<Float>.size
                state.entries.removeValue(forKey: oldest.key)
            }
            state.clock += 1
            state.entries[key] = (heights, state.clock)
            state.storedBytes += bytes
        }
    }
}
