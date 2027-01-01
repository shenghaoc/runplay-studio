import Foundation
import ZIPFoundation

// MARK: - Errors

/// Why a route archive path was refused.
///
/// A route path is untrusted input: it arrives from the export document, which
/// is the very thing being validated. Each reason is distinct so a caller (and a
/// test) can tell a traversal attempt from a plain malformed name.
public enum AppleHealthRoutePathRejection: String, Equatable, Sendable {
    /// The path was empty.
    case empty
    /// The path exceeded the policy's maximum length.
    case tooLong
    /// The path began with `/`.
    case absolute
    /// The path contained a backslash, a Windows-style separator that no Apple
    /// Health export produces.
    case backslash
    /// The path contained a `.` or `..` component.
    case traversal
    /// The path had an empty component, e.g. a doubled separator.
    case malformedSeparator
    /// The path was well formed but not under the export's route directory.
    case notUnderRouteDirectory
}

/// Failures specific to reading an Apple Health `export.zip`.
public enum AppleHealthArchiveError: Error, LocalizedError, Equatable, Sendable {

    /// The URL is not a local file. Apple Health exports are read from disk;
    /// nothing here fetches anything.
    case notALocalFile

    /// The file could not be opened as a ZIP archive.
    case cannotOpenArchive(String)

    /// The archive file is larger than the security policy allows.
    case archiveTooLarge(limitBytes: Int64)

    /// The archive holds more entries than the security policy allows.
    case tooManyEntries(limit: Int)

    /// The export offers more runs than the security policy lets one import
    /// review.
    case tooManyCandidates(limit: Int)

    /// No export document was found in the archive.
    case exportXMLNotFound

    /// More than one document in the export directory could be the export.
    ///
    /// Only the fallback lookup can produce this: the exact `export.xml` path
    /// wins, and without it the first listed path that matches ignoring case.
    /// The count is carried so the message can say how many candidates were
    /// seen.
    case ambiguousExportXML(candidateCount: Int)

    /// The single fallback candidate's root element was not `HealthData`.
    ///
    /// Guards against importing an unrelated `.xml` that merely happens to sit in
    /// the export directory.
    case documentIsNotAHealthExport(path: String)

    /// An entry's uncompressed content exceeded the byte cap.
    case entryTooLarge(path: String, limitBytes: Int64)

    /// Decompression would write more bytes than the archive declares.
    case entryExceedsDeclaredSize(path: String, declaredBytes: UInt64)

    /// The requested entry is not a readable route file in this archive.
    case routeEntryNotFound(String)

    /// The requested route path was refused before any lookup happened.
    case routePathRejected(path: String, reason: AppleHealthRoutePathRejection)

    /// The route entry is a symbolic link.
    ///
    /// A symlink is followed by the filesystem, so reading one would let the
    /// archive reach outside itself. Even under `workout-routes/` it is refused.
    case routeEntryIsSymlink(path: String)

    /// The route path matches no entry exactly and several ignoring case.
    ///
    /// Picking one would be a guess that could read another workout's route, so
    /// the read is refused, as the shared archive path policy refuses an
    /// ambiguous match.
    case ambiguousRouteEntry(path: String, matchCount: Int)

    /// An entry's extracted bytes do not match the checksum the archive records.
    ///
    /// A damaged entry can still decompress, so the bytes are not trusted until
    /// their checksum agrees.
    case entryChecksumMismatch(path: String)

    /// There is not enough free space to extract the document.
    case insufficientFreeSpace(requiredBytes: Int64, availableBytes: Int64)

    /// The private extraction directory or file could not be prepared.
    case extractionUnavailable(String)

    public var errorDescription: String? {
        // Whole sentences, one catalog key each, so a translator can reorder them.
        switch self {
        case .notALocalFile:
            return coreLocalized("Only local files can be read. Choose an export.zip saved on this Mac.")
        case .cannotOpenArchive(let detail):
            return coreLocalized("This file could not be opened as a ZIP archive. \(detail)")
        case .archiveTooLarge(let limitBytes):
            return coreLocalized("This archive is larger than the \(Self.formatted(limitBytes)) limit.")
        case .tooManyEntries(let limit):
            return coreLocalized("This archive holds more than \(limit) entries.")
        case .tooManyCandidates(let limit):
            return coreLocalized("This export holds more than \(limit) runs, more than one import can review.")
        case .exportXMLNotFound:
            return coreLocalized(
                "This ZIP does not contain an Apple Health export. It should hold \(AppleHealthExportParser.archiveRoot)/export.xml."
            )
        case .ambiguousExportXML(let candidateCount):
            return coreLocalized(
                "This ZIP holds \(candidateCount) possible Apple Health export documents. It should hold exactly one: \(AppleHealthExportParser.archiveRoot)/export.xml."
            )
        case .documentIsNotAHealthExport(let path):
            return coreLocalized("The file \(path) is not an Apple Health export document.")
        case .entryTooLarge(let path, let limitBytes):
            return coreLocalized("\(path) is larger than the \(Self.formatted(limitBytes)) limit.")
        case .entryExceedsDeclaredSize:
            return coreLocalized(
                "The export document expands beyond the size declared by its archive. It was not imported."
            )
        case .routeEntryNotFound(let path):
            return coreLocalized("The archive has no route file at \(path).")
        case .routePathRejected(let path, let reason):
            return coreLocalized(
                "The archive path \(path) is not usable as a route file (\(Self.describe(reason)))."
            )
        case .routeEntryIsSymlink(let path):
            return coreLocalized("The route file \(path) is a symbolic link, which is not read.")
        case .ambiguousRouteEntry(let path, let matchCount):
            return coreLocalized(
                "\(matchCount) route files in the archive match \(path) when letter case is ignored, so none of them is read."
            )
        case .entryChecksumMismatch(let path):
            return coreLocalized(
                "\(path) is damaged: its contents do not match the checksum the archive records."
            )
        case .insufficientFreeSpace(let requiredBytes, let availableBytes):
            return coreLocalized(
                "Importing needs about \(Self.formatted(requiredBytes)) of free space, but only \(Self.formatted(availableBytes)) is available."
            )
        case .extractionUnavailable(let detail):
            return coreLocalized("The import could not prepare a private working file. \(detail)")
        }
    }

    private static func describe(_ reason: AppleHealthRoutePathRejection) -> String {
        switch reason {
        case .empty: return coreLocalized("it is empty")
        case .tooLong: return coreLocalized("it is too long")
        case .absolute: return coreLocalized("it is an absolute path")
        case .backslash: return coreLocalized("it contains a backslash separator")
        case .traversal: return coreLocalized("it contains a parent-directory segment")
        case .malformedSeparator: return coreLocalized("it has an empty path component")
        case .notUnderRouteDirectory: return coreLocalized("it is not under the route directory")
        }
    }

    private static func formatted(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }
}

// MARK: - Result

/// What one read of `export.zip` produced.
public struct AppleHealthArchiveScanResult: Sendable {

    /// Candidates built from the scan, with duplicates already flagged.
    public var candidates: [AppleHealthWorkoutCandidate]

    /// Runs whose dates the scan could not read.
    public var droppedWorkoutCount: Int
}

// MARK: - Service

/// Reads an Apple Health `export.zip` into a scan and its candidates.
///
/// This is the only type that reads an Apple Health export's ZIP. The
/// parser gets the XML as a stream, and the import service asks this service for
/// route files.
///
/// The export document is extracted to a temporary file before parsing rather
/// than held in memory. Two facts make that the right trade: `ZIPFoundation`
/// extracts by push (`extract(_:consumer:)`) while the parser reads by pull
/// through an `InputStream`, and the parser's heart-rate ceiling fallback needs
/// to read the document twice. A file URL satisfies both and keeps memory
/// bounded regardless of how large the export is, which is the whole point of
/// streaming it.
///
/// The file is written into a private directory this app owns, mode `0700`, with
/// the file itself mode `0600`, and it is removed on every exit path — success,
/// thrown error, cancellation, and a ceiling refusal alike. A crash can outlive a
/// `defer`, so each import first sweeps any stale extraction file a previous run
/// left behind.
public actor AppleHealthArchiveService {

    /// Finite limits for untrusted archives.
    public let policy: WorkoutArchiveSecurityPolicy

    /// Decompression and write chunk size.
    private static let extractionBufferSize = 64 * 1024

    /// Prefix identifying extraction files this service owns.
    private static let extractionFilePrefix = "runplay-health-extraction-"

    /// How old an extraction file must be before a sweep may delete it.
    ///
    /// Age-gated rather than "delete everything", so a second copy of the app
    /// reading its own archive cannot delete a live extraction under the first.
    /// An import takes seconds; an hour-old file was left by a crash.
    private static let defaultStaleExtractionAge: TimeInterval = 3_600

    /// Bytes of the document read when peeking at its root element.
    private static let rootElementProbeBytes = 512 * 1024

    /// Where extraction files go in tests; `nil` uses the default directory.
    private let extractionRootOverride: URL?

    /// Individual route payload limit; never applied to the streamed export document.
    private let sourcePayloadByteLimit: Int64

    /// Age after which a sweep may delete an extraction file.
    private let staleExtractionAge: TimeInterval

    /// Free space available at a location, or `nil` when it cannot be read.
    private let availableCapacity: @Sendable (URL) -> Int64?

    public init(policy: WorkoutArchiveSecurityPolicy = .default) {
        self.policy = policy
        self.sourcePayloadByteLimit = Int64(WorkoutImportResourceLimits.maxSourceFileBytes)
        self.extractionRootOverride = nil
        self.staleExtractionAge = Self.defaultStaleExtractionAge
        self.availableCapacity = { Self.availableCapacityOnDisk(at: $0) }
    }

    /// Test seam: point extraction at a scratch directory and fake free space.
    init(
        policy: WorkoutArchiveSecurityPolicy,
        extractionRoot: URL?,
        staleExtractionAge: TimeInterval,
        availableCapacity: @escaping @Sendable (URL) -> Int64?,
        sourcePayloadByteLimit: Int64 = Int64(WorkoutImportResourceLimits.maxSourceFileBytes)
    ) {
        self.policy = policy
        self.sourcePayloadByteLimit = max(0, sourcePayloadByteLimit)
        self.extractionRootOverride = extractionRoot
        self.staleExtractionAge = staleExtractionAge
        self.availableCapacity = availableCapacity
    }

    public func containsHealthExport(archiveAt archiveURL: URL) async throws -> Bool {
        guard archiveURL.isFileURL else { throw AppleHealthArchiveError.notALocalFile }
        let archive = try openArchive(archiveURL)
        do {
            _ = try locateExportXML(in: listEntries(in: archive), archive: archive)
            return true
        } catch AppleHealthArchiveError.exportXMLNotFound, AppleHealthArchiveError.documentIsNotAHealthExport {
            return false
        }
    }

    /// Scan the archive and build candidates.
    ///
    /// - Parameters:
    ///   - archiveURL: A local `export.zip`.
    ///   - existingLibraryRuns: Windows of runs already stored, used to flag
    ///     incoming workouts that overlap something the user already has.
    ///   - isCancelled: Consulted between phases and during extraction. A
    ///     cancellation throws `CancellationError` and returns nothing, so a
    ///     caller never receives a partial scan.
    public func scan(
        archiveAt archiveURL: URL,
        existingLibraryRuns: [AppleHealthLibraryRunWindow] = [],
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> AppleHealthArchiveScanResult {
        guard archiveURL.isFileURL else { throw AppleHealthArchiveError.notALocalFile }

        let archive = try openArchive(archiveURL)
        let listing = try listEntries(in: archive)
        guard !isCancelled() else { throw CancellationError() }

        let document = try locateExportXML(in: listing, archive: archive)

        let temporaryURL = try extractToTemporaryFile(
            document.entry,
            path: document.path,
            from: archive,
            isCancelled: isCancelled
        )
        defer { try? FileManager.default.removeItem(at: temporaryURL) }

        guard !isCancelled() else { throw CancellationError() }

        // A file URL can be opened again, so the parser's ceiling fallback can
        // run its second pass without this service touching the archive twice.
        let scan = try AppleHealthExportParser().parse(
            openStream: {
                guard let stream = InputStream(url: temporaryURL) else {
                    throw AppleHealthArchiveError.cannotOpenArchive(
                        "the extracted export could not be reopened for reading"
                    )
                }
                return stream
            },
            isCancelled: isCancelled
        )

        var candidates = AppleHealthWorkoutCandidateBuilder.candidates(from: scan)
        // Checked on the built candidates, where the running filter lives,
        // rather than by restating that filter here.
        guard candidates.count <= policy.maxCandidateActivityCount else {
            throw AppleHealthArchiveError.tooManyCandidates(limit: policy.maxCandidateActivityCount)
        }
        // Each candidate says whether its named route file is here.
        for index in candidates.indices {
            guard let path = candidates[index].routeArchivePath else { continue }
            candidates[index].isRouteFileMissing = !resolvesToRouteFile(path, in: listing)
        }
        // After the route files, because a run with a route is kept over a copy
        // without one.
        AppleHealthWorkoutCandidateBuilder.flagDuplicates(in: &candidates, existingLibraryRuns: existingLibraryRuns)

        return AppleHealthArchiveScanResult(
            candidates: candidates,
            droppedWorkoutCount: scan.droppedWorkoutCount
        )
    }

    /// Read one route file, by the archive-relative path a scan reported.
    ///
    /// The path must be a normalized route file under the export's
    /// `workout-routes` directory. Restricting it keeps this from becoming a
    /// general "read any entry" API, which is the shape a path-traversal bug
    /// needs. The checks are explicit — absolute paths, `..`, and backslashes are
    /// refused rather than normalized away — and a symbolic link is refused even
    /// when it sits under the route directory, because following one would let
    /// the archive read outside itself.
    public nonisolated func routeGPXData(
        forArchivePath archivePath: String,
        archiveAt archiveURL: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) async throws -> Data {
        guard archiveURL.isFileURL else { throw AppleHealthArchiveError.notALocalFile }

        let normalized = try Self.validatedRoutePath(archivePath, maxLength: policy.maxPathLength)

        let archive = try openArchive(archiveURL)
        let listing = try listEntries(in: archive)
        guard !isCancelled() else { throw CancellationError() }

        guard let entry = try entry(matching: normalized, in: listing) else {
            throw AppleHealthArchiveError.routeEntryNotFound(archivePath)
        }
        guard entry.type != .symlink else {
            throw AppleHealthArchiveError.routeEntryIsSymlink(path: normalized)
        }

        let limitBytes = sourceByteLimit
        guard entry.uncompressedSize <= UInt64(max(0, limitBytes)) else {
            throw AppleHealthArchiveError.entryTooLarge(
                path: normalized,
                limitBytes: limitBytes
            )
        }

        // The import plans its memory with the declared size, so the data must
        // not grow beyond it. The guard above keeps it under the limit.
        let declaredBytes = Int(entry.uncompressedSize)
        var data = Data()
        data.reserveCapacity(declaredBytes)
        let checksum = try Self.extract(entry, from: archive) { chunk in
            guard chunk.count <= declaredBytes - data.count else {
                throw AppleHealthArchiveError.entryExceedsDeclaredSize(
                    path: normalized,
                    declaredBytes: entry.uncompressedSize
                )
            }
            if isCancelled() { throw CancellationError() }
            data.append(chunk)
        }
        // ZIPFoundation returns the checksum of what it extracted without
        // comparing it, so a damaged entry would otherwise pass as the route.
        guard checksum == entry.checksum else {
            throw AppleHealthArchiveError.entryChecksumMismatch(path: normalized)
        }
        return data
    }

    /// The declared size of each route, or 0 for no route or one that
    /// `routeGPXData` would refuse for its size.
    nonisolated func routeSizes(forArchivePaths paths: [String?], archiveAt archiveURL: URL) async throws -> [Int] {
        let listing = try listEntries(in: openArchive(archiveURL))
        return paths.map { path in
            guard let path, let entry = try? entry(matching: path, in: listing),
                  entry.uncompressedSize <= UInt64(max(0, sourceByteLimit))
            else { return 0 }
            return Int(entry.uncompressedSize)
        }
    }

    /// Extracts an entry and returns its checksum. A damaged ZIP becomes an
    /// error that a reader understands.
    private static func extract(_ entry: Entry, from archive: Archive, consumer: Consumer) throws -> CRC32 {
        do {
            return try archive.extract(entry, bufferSize: extractionBufferSize, consumer: consumer)
        } catch where error.isZIPFoundationError {
            throw AppleHealthArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
    }

    // MARK: - Route path validation

    /// Normalize and vet a route path, refusing anything that could escape.
    ///
    /// Unlike the listing's validator, this one does not unify backslashes to
    /// slashes: a backslash here is not noise to be normalized but a second
    /// separator to be refused. Nothing is returned unless the input is already
    /// normalized.
    static func validatedRoutePath(_ raw: String, maxLength: Int) throws -> String {
        guard !raw.isEmpty else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .empty)
        }
        guard raw.count <= maxLength else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .tooLong)
        }
        guard !raw.hasPrefix("/") else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .absolute)
        }
        guard !raw.contains("\\") else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .backslash)
        }

        // Split without dropping empties, so a doubled separator stays visible.
        let components = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: \.isEmpty) else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .malformedSeparator)
        }
        guard !components.contains(".") && !components.contains("..") else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .traversal)
        }
        guard isRoutePath(raw) else {
            throw AppleHealthArchiveError.routePathRejected(path: raw, reason: .notUnderRouteDirectory)
        }
        return raw
    }

    // MARK: - Archive opening and listing

    /// The product limit on one route GPX payload. The streamed XML is exempt.
    ///
    /// Shared with every other importer rather than restated, so the app accepts
    /// exactly one payload size everywhere.
    private nonisolated var sourceByteLimit: Int64 {
        min(policy.maxUncompressedEntryBytes, sourcePayloadByteLimit)
    }

    private nonisolated func openArchive(_ url: URL) throws -> Archive {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           Int64(size) > policy.maxArchiveFileBytes {
            throw AppleHealthArchiveError.archiveTooLarge(limitBytes: policy.maxArchiveFileBytes)
        }
        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw AppleHealthArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
    }

    /// A validated, de-duplicated view of the archive's entries.
    private struct EntryListing {
        /// First entry per normalized path.
        var byPath: [String: Entry]
        /// Normalized paths in archive order.
        var paths: [String]
        /// Normalized paths keyed by their lowercased form.
        var pathsByLowercased: [String: [String]]
    }

    private nonisolated func listEntries(in archive: Archive) throws -> EntryListing {
        var byPath: [String: Entry] = [:]
        var paths: [String] = []
        var pathsByLowercased: [String: [String]] = [:]
        var count = 0

        for entry in archive {
            count += 1
            if count > policy.maxEntryCount {
                throw AppleHealthArchiveError.tooManyEntries(limit: policy.maxEntryCount)
            }
            guard entry.type != .directory else { continue }

            // An entry name is untrusted input: a traversal path or an absolute
            // path is dropped here rather than resolved. `shouldIgnore` drops the
            // JPEG/HEIC/__MACOSX noise a real export carries.
            guard case .valid(let normalized) = WorkoutArchivePathValidator.validate(
                entry.path,
                maxLength: policy.maxPathLength
            ) else { continue }
            guard !WorkoutArchivePathValidator.shouldIgnore(normalized) else { continue }

            // Two entries can normalize to one path; the first wins so a later
            // duplicate cannot quietly replace an entry already listed.
            guard byPath[normalized] == nil else { continue }
            byPath[normalized] = entry
            paths.append(normalized)
            pathsByLowercased[normalized.lowercased(), default: []].append(normalized)
        }

        return EntryListing(byPath: byPath, paths: paths, pathsByLowercased: pathsByLowercased)
    }

    /// The entry a normalized path names: the exact path when it is listed,
    /// otherwise the one path that matches it ignoring case.
    ///
    /// Several case-insensitive matches throw rather than resolve to whichever the
    /// archive lists first.
    private nonisolated func entry(matching normalizedPath: String, in listing: EntryListing) throws -> Entry? {
        if let exact = listing.byPath[normalizedPath] { return exact }
        let matches = listing.pathsByLowercased[normalizedPath.lowercased()] ?? []
        guard matches.count <= 1 else {
            throw AppleHealthArchiveError.ambiguousRouteEntry(
                path: normalizedPath,
                matchCount: matches.count
            )
        }
        return matches.first.flatMap { listing.byPath[$0] }
    }

    /// Whether `routeGPXData` would find a route file for a workout's reference:
    /// a path under the route directory that names, exactly or unambiguously
    /// ignoring case, a regular file. A symlink is a refusal in `routeGPXData`,
    /// so it does not satisfy a reference here.
    private func resolvesToRouteFile(_ path: String, in listing: EntryListing) -> Bool {
        guard Self.isRoutePath(path), let entry = try? entry(matching: path, in: listing) else {
            return false
        }
        return entry.type == .file
    }

    /// Whether a normalized path sits under the export's route directory.
    ///
    /// Compared ignoring case, as every other lookup here is: an export whose
    /// root or route directory differs only in case still has its document found
    /// by the case-insensitive lookup, so its routes must be found the same way.
    private static func isRoutePath(_ normalizedPath: String) -> Bool {
        normalizedPath.lowercased().hasPrefix("\(AppleHealthExportParser.archiveRoot)/workout-routes/")
    }

    // MARK: - Locating the export document

    private func locateExportXML(
        in listing: EntryListing,
        archive: Archive
    ) throws -> (path: String, entry: Entry) {
        let expectedPath = "\(AppleHealthExportParser.archiveRoot)/export.xml"

        if let entry = listing.byPath[expectedPath] {
            return (expectedPath, entry)
        }

        let loweredExpected = expectedPath.lowercased()
        if let path = listing.paths.first(where: { $0.lowercased() == loweredExpected }),
           let entry = listing.byPath[path] {
            return (path, entry)
        }

        // Apple translates the document's filename for some locales, so one `.xml`
        // sitting directly inside the export directory is also accepted — but
        // only as a fallback with two independent guards, because a directory can
        // hold any number of unrelated `.xml` files:
        //
        //   1. Exactly one candidate, or the import is refused and the message
        //      names how many were seen. Picking one of several would be a guess
        //      that silently decides which workouts the user gets.
        //   2. Its root element must be `HealthData`, so an unrelated document
        //      that merely shares the directory is not imported.
        let root = AppleHealthExportParser.archiveRoot
        let directCandidates = listing.paths.filter { path in
            (path as NSString).deletingLastPathComponent == root
                && (path as NSString).pathExtension.lowercased() == "xml"
        }.sorted()

        guard directCandidates.count <= 1 else {
            throw AppleHealthArchiveError.ambiguousExportXML(candidateCount: directCandidates.count)
        }
        guard let path = directCandidates.first, let entry = listing.byPath[path] else {
            throw AppleHealthArchiveError.exportXMLNotFound
        }
        guard try isHealthDataDocument(entry, in: archive) else {
            throw AppleHealthArchiveError.documentIsNotAHealthExport(path: path)
        }
        return (path, entry)
    }

    /// Whether the entry's first element is `HealthData`.
    ///
    /// Reads only the head of the entry: the answer is in its first bytes, and a
    /// translated export document can be hundreds of megabytes.
    private func isHealthDataDocument(_ entry: Entry, in archive: Archive) throws -> Bool {
        var head = Data()
        head.reserveCapacity(Self.rootElementProbeBytes)

        /// Stops the push-based extractor once the head is large enough.
        struct ProbeComplete: Error {}

        do {
            _ = try archive.extract(
                entry,
                bufferSize: Self.extractionBufferSize,
                skipCRC32: true
            ) { chunk in
                head.append(chunk)
                if head.count >= Self.rootElementProbeBytes { throw ProbeComplete() }
            }
        } catch is ProbeComplete {
            // The head is complete; the rest of the entry was never needed.
        } catch {
            throw AppleHealthArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }

        guard let name = Self.firstElementName(in: head) else { return false }
        return name.caseInsensitiveCompare("HealthData") == .orderedSame
    }

    /// The first element name in an XML head.
    private static func firstElementName(in data: Data) -> String? {
        /// Stops the parser at the first element.
        final class RootElementReader: NSObject, XMLParserDelegate {
            var name: String?

            func parser(
                _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]
            ) {
                name = elementName
                parser.abortParsing()
            }
        }
        let reader = RootElementReader()
        let parser = XMLParser(data: data)
        unsafe parser.delegate = reader
        parser.parse()
        return reader.name
    }

    // MARK: - Extraction

    /// Extract the document into a private file this app owns.
    ///
    /// - Returns: The file's URL. The caller owns its lifetime and removes it.
    private func extractToTemporaryFile(
        _ entry: Entry,
        path: String,
        from archive: Archive,
        isCancelled: @Sendable () -> Bool
    ) throws -> URL {
        // The size the archive declares for the entry: its data descriptor's
        // when it has one, otherwise the central directory's. The free-space
        // check and the write guard both use it.
        let declaredBytes = entry.uncompressedSize
        let directory = try prepareExtractionDirectory()
        sweepStaleExtractions(in: directory)
        if let available = availableCapacity(directory), declaredBytes > UInt64(max(0, available)) {
            throw AppleHealthArchiveError.insufficientFreeSpace(
                requiredBytes: Int64(clamping: declaredBytes),
                availableBytes: available
            )
        }

        let fileURL = directory.appendingPathComponent(
            "\(Self.extractionFilePrefix)\(UUID().uuidString).xml"
        )

        var needsCleanup = true
        defer {
            if needsCleanup { try? FileManager.default.removeItem(at: fileURL) }
        }

        let fileManager = FileManager.default
        do {
            // An empty throwing write creates the file, so a failure is not
            // hidden behind `FileManager.createFile`'s `Bool`.
            try Data().write(to: fileURL)
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            throw AppleHealthArchiveError.extractionUnavailable(error.localizedDescription)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: fileURL)
        } catch {
            throw AppleHealthArchiveError.extractionUnavailable(error.localizedDescription)
        }
        defer { try? handle.close() }

        var written: UInt64 = 0
        let checksum = try Self.extract(entry, from: archive) { chunk in
            // Check before writing and subtract before adding, avoiding overflow
            // while guaranteeing the on-disk file never exceeds its declaration.
            guard UInt64(chunk.count) <= declaredBytes - written else {
                throw AppleHealthArchiveError.entryExceedsDeclaredSize(path: path, declaredBytes: declaredBytes)
            }
            if isCancelled() { throw CancellationError() }
            try handle.write(contentsOf: chunk)
            written += UInt64(chunk.count)
        }
        // As for a route: ZIPFoundation returns the checksum without comparing
        // it, and a damaged document that still decompresses could still parse.
        guard checksum == entry.checksum else {
            throw AppleHealthArchiveError.entryChecksumMismatch(path: path)
        }

        needsCleanup = false
        return fileURL
    }

    /// The private directory extraction writes into.
    ///
    /// The app's caches directory, not a shared temporary path, and mode `0700`.
    /// A caches directory already belongs to this user, but the explicit mode
    /// keeps the export unreadable to other accounts and to any process that
    /// walks shared temporary storage.
    private func prepareExtractionDirectory() throws -> URL {
        let directory = extractionRootOverride ?? Self.defaultExtractionDirectory()
        let fileManager = FileManager.default
        do {
            if !fileManager.fileExists(atPath: directory.path) {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            // Tighten the mode even when the directory already existed, since a
            // directory created by another code path could be more permissive.
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
        } catch {
            throw AppleHealthArchiveError.extractionUnavailable(error.localizedDescription)
        }
        return directory
    }

    /// Delete extraction files a previous run left behind.
    ///
    /// A crash or a kill skips `defer`, so the file survives with the export's
    /// contents. Only files this service named, and only ones older than
    /// `staleExtractionAge`, are removed, so a concurrent import's live file is
    /// never taken.
    private func sweepStaleExtractions(in directory: URL) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-staleExtractionAge)
        for url in contents {
            guard url.lastPathComponent.hasPrefix(Self.extractionFilePrefix) else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true else { continue }
            guard let modified = values?.contentModificationDate, modified < cutoff else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    /// The app-owned directory extraction files live in.
    ///
    /// Internal rather than private so a test can assert the location is the
    /// app's own directory and not a shared temporary path.
    static func defaultExtractionDirectory() -> URL {
        URL.cachesDirectory
            .appendingPathComponent("RunPlayStudio", isDirectory: true)
            .appendingPathComponent("AppleHealthExtractions", isDirectory: true)
    }

    /// Free space at a location, preferring the figure that accounts for purgeable
    /// space, or `nil` when the volume cannot report one.
    static func availableCapacityOnDisk(
        at url: URL,
        capacityProvider: @Sendable (URL) throws -> (important: Int64?, plain: Int64?) = { url in
            let values = try url.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ])
            return (values.volumeAvailableCapacityForImportantUsage,
                    values.volumeAvailableCapacity.map(Int64.init))
        }
    ) -> Int64? {
        guard let values = try? capacityProvider(url) else { return nil }
        // Sandboxed capacity queries can report a non-nil zero for important
        // usage while the ordinary capacity still reports usable disk space.
        if let important = values.important, important > 0 { return important }
        return values.plain
    }
}
