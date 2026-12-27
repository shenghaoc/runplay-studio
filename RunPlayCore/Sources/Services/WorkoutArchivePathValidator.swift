import Foundation

/// Result of validating and normalizing an archive-relative path.
public enum WorkoutArchivePathValidation: Equatable, Sendable {
    case valid(normalized: String)
    case rejected(reason: String)
}

/// Strict path validation for untrusted ZIP entry names.
///
/// Even when entry data is only consumed in memory, paths are used for
/// metadata matching and diagnostics and must never be trusted raw.
public enum WorkoutArchivePathValidator {

    /// Validate and normalize an archive entry path.
    ///
    /// - Parameters:
    ///   - path: Raw path as reported by the archive.
    ///   - maxLength: Maximum allowed path length.
    /// - Returns: Normalized forward-slash path without leading `./`, or rejection.
    public static func validate(
        _ path: String,
        maxLength: Int = WorkoutArchiveSecurityPolicy.default.maxPathLength
    ) -> WorkoutArchivePathValidation {
        if let reason = rawPathRejection(path, maxLength: maxLength) {
            return .rejected(reason: reason)
        }

        let unified = path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if unified.isEmpty {
            return .rejected(reason: "Empty path after normalization")
        }

        var components: [String] = []
        for raw in unified.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(raw)
            if part == "." {
                continue
            }
            if part == ".." {
                return .rejected(reason: "Path traversal")
            }
            if part.isEmpty {
                return .rejected(reason: "Malformed path separators")
            }
            components.append(part)
        }

        if components.isEmpty {
            return .rejected(reason: "Empty path after normalization")
        }

        let normalized = components.joined(separator: "/")
        if normalized.count > maxLength {
            return .rejected(reason: "Path exceeds maximum length")
        }
        return .valid(normalized: normalized)
    }

    /// The rejection reason for a raw path that is empty, too long, holds a
    /// NUL, is absolute, or holds a colon (a Windows drive or another colon
    /// form); nil otherwise.
    private static func rawPathRejection(_ path: String, maxLength: Int) -> String? {
        if path.isEmpty {
            return "Empty path"
        }
        if path.count > maxLength {
            return "Path exceeds maximum length"
        }
        if path.contains("\0") {
            return "Path contains NUL character"
        }
        // Reject absolute POSIX and Windows paths.
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            return "Absolute path"
        }
        if path.contains(":") {
            // Windows drive (`C:`) or alternate data stream style paths.
            let beforeColon = path.prefix(while: { $0 != ":" })
            if beforeColon.count == 1, beforeColon.first?.isLetter == true {
                return "Windows drive path"
            }
            // Also reject other colon forms for safety.
            return "Path contains colon"
        }
        return nil
    }

    /// Whether an entry should be ignored (macOS junk, photos, etc.).
    public static func shouldIgnore(_ normalizedPath: String) -> Bool {
        let lower = normalizedPath.lowercased()
        let filename = (normalizedPath as NSString).lastPathComponent.lowercased()

        if filename == ".ds_store" { return true }
        if filename.hasPrefix("._") { return true }
        if isInIgnoredFolder(lower) { return true }
        if hasMediaExtension(lower) {
            return true
        }
        return false
    }

    /// Whether a lowercased path is in a macOS resource-fork, photos, media
    /// or profile folder, at the top level or nested.
    private static func isInIgnoredFolder(_ lower: String) -> Bool {
        if lower.hasPrefix("__macosx/") || lower.contains("/__macosx/") { return true }
        if lower.hasPrefix("photos/") || lower.contains("/photos/") { return true }
        if lower.hasPrefix("media/") || lower.contains("/media/") { return true }
        if lower.hasPrefix("profile/") || lower.contains("/profile/") { return true }
        return false
    }

    /// Whether a lowercased path names an image or a video.
    private static func hasMediaExtension(_ lower: String) -> Bool {
        lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
            || lower.hasSuffix(".png") || lower.hasSuffix(".gif")
            || lower.hasSuffix(".heic") || lower.hasSuffix(".mp4")
            || lower.hasSuffix(".mov")
    }

    /// Match a metadata filename to an archive entry path.
    ///
    /// The first of these that matches wins: the exact normalized path, a
    /// unique path suffix, a unique filename, then the path and the filename
    /// without regard to case. The target is ambiguous when its exact path
    /// repeats in the archive, or when several paths match a caseless step.
    public static func matchPath(
        _ target: String,
        in entries: [String]
    ) -> PathMatchResult {
        matchPath(target, index: PathIndex(entries: entries.map { (path: $0, value: ()) }))
    }

    /// Match using the index of an archive, built once for all metadata rows.
    public static func matchPath<Value>(
        _ target: String,
        index: PathIndex<Value>
    ) -> PathMatchResult {
        let validation = validate(target)
        guard case .valid(let normalizedTarget) = validation else {
            return .none
        }

        if index.ambiguousExact.contains(normalizedTarget) {
            return .ambiguous
        }
        if index.exact[normalizedTarget] != nil {
            return .exact(normalizedTarget)
        }

        // Suffix: activities/foo.gpx vs export/activities/foo.gpx
        let targetLast = (normalizedTarget as NSString).lastPathComponent
        if let paths = index.bySuffix[normalizedTarget], paths.count == 1, let only = paths.first {
            return .exact(only)
        }
        if let paths = index.bySuffix[targetLast], paths.count == 1, let only = paths.first {
            return .exact(only)
        }
        // Ambiguous exact basenames fall through to case-insensitive resolution.

        let lowerTarget = normalizedTarget.lowercased()
        if let result = caseInsensitiveMatch(index.byLowercased[lowerTarget]) {
            return result
        }

        let lowerLast = targetLast.lowercased()
        if let result = caseInsensitiveMatch(index.byLowercasedLastComponent[lowerLast]) {
            return result
        }

        return .none
    }

    /// A case-insensitive match when exactly one path shares the lowercased
    /// key, ambiguous when several do, and nil when none does.
    private static func caseInsensitiveMatch(_ paths: [String]?) -> PathMatchResult? {
        if let paths {
            if paths.count == 1, let only = paths.first {
                return .caseInsensitive(only)
            }
            if paths.count > 1 {
                return .ambiguous
            }
        }
        return nil
    }

    public enum PathMatchResult: Equatable, Sendable {
        case exact(String)
        case caseInsensitive(String)
        case ambiguous
        case none
    }

    /// The entries of one archive by path: the one lookup for metadata
    /// matching and for reading an entry. `Value` is what the archive holds
    /// at a path.
    public struct PathIndex<Value> {
        /// The value at each normalized path that one entry has.
        public private(set) var exact: [String: Value] = [:]
        /// Exact normalized paths with multiple entries. These must never resolve
        /// to an arbitrary archive member.
        public private(set) var ambiguousExact = Set<String>()
        public private(set) var byLowercased: [String: [String]] = [:]
        public private(set) var byLowercasedLastComponent: [String: [String]] = [:]
        /// Paths keyed by every suffix path component chain (`a/b/c`, `b/c`, `c`).
        public private(set) var bySuffix: [String: [String]] = [:]

        public init(entries: [(path: String, value: Value)]) {
            exact.reserveCapacity(entries.count)
            for (path, value) in entries {
                if ambiguousExact.contains(path) {
                    // A third entry at a repeated path changes nothing.
                } else if exact.updateValue(value, forKey: path) != nil {
                    exact[path] = nil
                    ambiguousExact.insert(path)
                }
                byLowercased[path.lowercased(), default: []].append(path)
                // Register all suffix forms so `activities/1.gpx` matches `export/activities/1.gpx`.
                let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                for start in parts.indices {
                    bySuffix[parts[start...].joined(separator: "/"), default: []].append(path)
                }
                if let last = parts.last {
                    byLowercasedLastComponent[last.lowercased(), default: []].append(path)
                }
            }
        }

        /// The value at a path: the entry with exactly this path, or the one
        /// entry whose path differs only in letter case. A repeated path has
        /// no value.
        public func value(at path: String) -> Value? {
            if let value = exact[path] {
                return value
            }
            guard let matches = byLowercased[path.lowercased()], matches.count == 1 else { return nil }
            return exact[matches[0]]
        }
    }
}
