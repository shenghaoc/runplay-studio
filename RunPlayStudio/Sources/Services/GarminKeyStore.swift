import Foundation
import Security

/// Keeps the user's Garmin API key in the login keychain, and nowhere else.
/// The app uses ``keychain``; a test passes its own functions.
///
/// The app is signed ad hoc and has no entitlements, so the data protection
/// keychain refuses it. In the login keychain an item belongs to the build
/// that saved it: after an update macOS asks the user before it gives the key
/// to the new build. These calls can wait for that answer.
nonisolated struct GarminKeyStore: Sendable {
    /// Whether a key is saved. macOS does not ask the user for this.
    var hasKey: @Sendable () -> Bool
    var load: @Sendable () throws -> String?
    var save: @Sendable (String) throws -> Void
    var remove: @Sendable () throws -> Void

    struct Failure: LocalizedError, Equatable {
        let status: OSStatus
        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            return studioLocalized("The Garmin API key could not be read from or saved to your keychain. \(reason)")
        }
    }

    static let keychain = keychain(service: (Bundle.main.bundleIdentifier ?? "RunPlayStudio") + ".garmin-connect")

    static func keychain(service: String) -> GarminKeyStore {
        @Sendable func item(_ more: [CFString: Any] = [:]) -> CFDictionary {
            let base: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: "personal-api-key",
            ]
            return base.merging(more) { $1 } as CFDictionary
        }
        @Sendable func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw Failure(status: status) }
        }
        @Sendable func remove() throws {
            let status = SecItemDelete(item())
            if status != errSecItemNotFound { try check(status) }
        }
        return GarminKeyStore(
            hasKey: { SecItemCopyMatching(item([kSecReturnAttributes: true]), nil) == errSecSuccess },
            load: {
                var result: CFTypeRef?
                let status = SecItemCopyMatching(item([kSecReturnData: true]), &result)
                if status == errSecItemNotFound { return nil }
                try check(status)
                return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
            },
            save: { key in
                // A new item, not an update: it then belongs to this build.
                try remove()
                try check(SecItemAdd(item([kSecValueData: Data(key.utf8), kSecAttrLabel: "RunPlay Studio – Garmin Connect"]), nil)) // l10n-exempt: item name in Keychain Access
            },
            remove: remove
        )
    }
}
