import Foundation
import CryptoKit

/// SHA-256 content fingerprinting using Apple CryptoKit.
///
/// Digests are lowercase hexadecimal. Do not implement a custom hash.
enum ContentHasher {
    /// ASCII nibble table for lowercase hex (`0-9a-f`). Static so every digest
    /// shares one 16-byte table instead of rebuilding character storage.
    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var hex: [UInt8] = []
        hex.reserveCapacity(SHA256.byteCount * 2)
        for byte in digest {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: hex, as: UTF8.self)
    }
}

/// Injects CryptoKit hashing into core services.
///
/// `RunPlayCore` depends on `ContentDigesting`, so its tests can inject a
/// deterministic stand-in.
public struct CryptoKitContentDigest: ContentDigesting {
    public init() {}

    public func sha256Hex(of data: Data) -> String {
        ContentHasher.sha256Hex(of: data)
    }
}
