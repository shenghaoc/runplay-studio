import Foundation
import ZIPFoundation

/// Errors raised by archive open / recognition.
enum WorkoutArchiveError: Error, LocalizedError, Equatable, Sendable {
    case archiveTooLarge
    case cannotOpenArchive(String)
    case tooManyEntries
    case cancelled

    var errorDescription: String? {
        switch self {
        case .archiveTooLarge:
            return coreLocalized("This archive exceeds the maximum supported size.")
        case .cannotOpenArchive(let detail):
            return coreLocalized("Could not open the archive. \(detail)")
        case .tooManyEntries:
            return coreLocalized("This archive has too many entries to process safely.")
        case .cancelled:
            return coreLocalized("Archive operation was cancelled.")
        }
    }
}

extension Error {
    /// ZIPFoundation's errors have no text for a reader ("ArchiveError error
    /// 13"), and one of the types is not public.
    var isZIPFoundationError: Bool { (self as NSError).domain.contains("ZIPFoundation") }

    /// Why a ZIP could not be read, in words for a reader.
    var zipFailureDescription: String {
        isZIPFoundationError ? coreLocalized("It is damaged or is not a ZIP file.") : localizedDescription
    }
}

/// Actor that owns ZIP access, GZIP unwrap, hashing, and activity parsing.
///
/// Never runs on the main actor. Does not extract the full archive to disk.
public actor StravaArchiveService {

    public let policy: WorkoutArchiveSecurityPolicy
    private let gzipDecoder: GZIPDecoder
    private let csvParser: WorkoutArchiveCSVParser

    public init(policy: WorkoutArchiveSecurityPolicy = .default) {
        self.policy = policy
        self.gzipDecoder = GZIPDecoder(
            maxOutputBytes: Int(policy.maxUncompressedEntryBytes),
            cancellationCheckStride: policy.cancellationCheckStride
        )
        self.csvParser = WorkoutArchiveCSVParser(policy: policy)
    }

    // MARK: - Scan

    /// Whether the archive holds an activities.csv, the table of a Strava bulk
    /// export. Reads the entry list only. Throws when the file is no archive.
    public func containsActivityTable(archiveAt url: URL) async throws -> Bool {
        // No index: a ZIP of any kind comes here, and an index of deep folders
        // is much larger than the entry list.
        var isFound = false
        try forEachFile(in: openArchive(at: url)) { path, _ in
            if (path as NSString).lastPathComponent.lowercased() == "activities.csv" { isFound = true }
        }
        return isFound
    }

    public func scanArchive(
        at url: URL,
        existingWorkouts: [WorkoutSummary]
    ) async throws -> WorkoutArchiveScanResult {
        try Task.checkCancellation()

        let archive = try openArchive(at: url)
        let index = try entryIndex(of: archive)

        // An activities.csv with rows, and either a row that names an entry of
        // the archive or any supported activity file.
        guard let rows = try stravaMetadataRows(in: archive, index: index), !rows.isEmpty,
              Self.hasMappedRows(rows, index: index)
                || index.byLowercased.keys.contains(where: {
                    WorkoutArchiveActivityFormat.detect(fromPath: $0) != .unsupported
                })
        else {
            return WorkoutArchiveScanResult()
        }

        return WorkoutArchiveScanResult(
            candidates: WorkoutArchiveCandidateBuilder.buildCandidates(
                metadataRows: rows,
                pathIndex: index,
                sizes: { (Int64($0.compressedSize), Int64($0.uncompressedSize)) },
                existingWorkouts: existingWorkouts,
                policy: policy
            ),
            isRecognizedStravaExport: true
        )
    }

    /// Opens a local archive that is within the archive size limit.
    private func openArchive(at url: URL) throws -> Archive {
        // Reject non-local URLs before any filesystem access or ZIP open.
        guard url.isFileURL else {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Only local file URLs are supported")
            )
        }

        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if Int64(fileSize) > policy.maxArchiveFileBytes {
            throw WorkoutArchiveError.archiveTooLarge
        }

        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
    }

    /// The entries of an opened archive by path, from one pass over it.
    private typealias EntryIndex = WorkoutArchivePathValidator.PathIndex<Entry>

    private func entryIndex(of archive: Archive) throws -> EntryIndex {
        var entries: [(path: String, value: Entry)] = []
        // A repeated path stays in the index, which marks it ambiguous
        // rather than resolving it to an arbitrary entry.
        try forEachFile(in: archive) { entries.append(($0, $1)) }
        return EntryIndex(entries: entries)
    }

    /// Visits the regular files of an archive that have a safe path, with that
    /// path. Junk, media and nested archives are left out. Each visited entry
    /// has declared sizes within `Int64`.
    private func forEachFile(in archive: Archive, _ visit: (String, Entry) -> Void) throws {
        var entryCount = 0
        for entry in archive {
            entryCount += 1
            if entryCount > policy.maxEntryCount {
                throw WorkoutArchiveError.tooManyEntries
            }
            if entryCount % policy.cancellationCheckStride == 0 {
                try Task.checkCancellation()
            }
            // Directories, symlinks and special types are never read.
            guard entry.type == .file,
                  case .valid(let normalized) = WorkoutArchivePathValidator.validate(
                    entry.path,
                    maxLength: policy.maxPathLength
                  ),
                  !WorkoutArchivePathValidator.shouldIgnore(normalized),
                  // Nested zip is never extracted.
                  !normalized.lowercased().hasSuffix(".zip")
            else {
                continue
            }
            guard entry.compressedSize <= UInt64(Int64.max) else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry compressed size exceeds the supported limit")
                )
            }
            guard entry.uncompressedSize <= UInt64(Int64.max) else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry uncompressed size exceeds the supported limit")
                )
            }
            visit(normalized, entry)
        }
    }

    /// The shallowest activities.csv of an archive, at any depth; the first
    /// in archive order among equals.
    private static func activitiesCSVPath(in index: EntryIndex) -> String? {
        index.byLowercasedLastComponent["activities.csv"]?.min {
            $0.split(separator: "/").count < $1.split(separator: "/").count
        }
    }

    /// The rows of the archive's activities.csv, or nil when the archive has
    /// none or it cannot be read or parsed. An oversized CSV is refused.
    private func stravaMetadataRows(
        in archive: Archive,
        index: EntryIndex
    ) throws -> [StravaActivityMetadataRow]? {
        guard let csvPath = Self.activitiesCSVPath(in: index) else { return nil }
        if let entry = index.value(at: csvPath) {
            if Int64(entry.uncompressedSize) > policy.maxMetadataCSVBytes {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("activities.csv exceeds size limit.")
                )
            }
            if Int64(entry.compressedSize) > policy.maxMetadataCSVBytes {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("activities.csv compressed size exceeds limit.")
                )
            }
        }
        do {
            let data = try readEntry(
                path: csvPath,
                archive: archive,
                index: index,
                maxUncompressed: Int(policy.maxMetadataCSVBytes)
            )
            return try csvParser.parseStravaActivitiesCSV(from: data).rows
        } catch is CancellationError {
            throw WorkoutArchiveError.cancelled
        } catch WorkoutArchiveCSVError.cancelled {
            throw WorkoutArchiveError.cancelled
        } catch {
            return nil
        }
    }

    /// Whether any metadata row names a file the archive holds.
    private static func hasMappedRows(_ rows: [StravaActivityMetadataRow], index: EntryIndex) -> Bool {
        rows.contains { row in
            guard let filename = row.filename, !filename.isEmpty else { return false }
            switch WorkoutArchivePathValidator.matchPath(filename, index: index) {
            case .exact, .caseInsensitive: return true
            default: return false
            }
        }
    }

    // MARK: - Import

    /// Imports the new runs of a scan: the candidates that are ready. A
    /// duplicate or a possible duplicate is never imported.
    ///
    /// `elevationCorrection`, when present, corrects each activity's elevation
    /// before it is staged; a failed correction never fails the activity.
    public func importNewRuns(
        of scan: WorkoutArchiveScanResult,
        from archiveURL: URL,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection? = nil,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutBatchImportReport {
        try Task.checkCancellation()
        let candidates = scan.newRuns
        let archive = try openArchive(at: archiveURL)
        let index = try entryIndex(of: archive)

        var batchHashes = Set<String>()
        return try await WorkoutBatchImport.run(
            count: candidates.count,
            unreadableInScanCount: scan.counts.unreadableCount,
            parseWindow: parseWindow,
            into: storeActor,
            elevationCorrection: elevationCorrection,
            progress: progress,
            read: { position in
                try self.readActivity(
                    of: candidates[position],
                    from: archive,
                    index: index,
                    existingWorkouts: existingWorkouts,
                    batchHashes: &batchHashes
                )
            },
            parse: { read in try Self.parsedWorkout(for: read.candidate, activityBytes: read.bytes, hash: read.hash) }
        )
    }

    // MARK: - Preparing one candidate

    /// The activity file of one candidate, with its content hash.
    private struct ActivityRead: Sendable {
        let candidate: WorkoutArchiveCandidate
        let bytes: Data
        let hash: String
    }

    /// Candidates parsed at the same time: the policy's `parsingConcurrency`,
    /// and no more than the processors in use. Parsing is most of an import;
    /// staging stays serial on the store actor. The bound also caps the
    /// activity files and parsed workouts held at once. With a bound of one
    /// the import is serial.
    public nonisolated var parseWindow: Int {
        max(1, min(policy.parsingConcurrency, ProcessInfo.processInfo.activeProcessorCount))
    }

    /// Reads and unwraps one candidate's file. Content that the library or an
    /// earlier candidate of this import holds is skipped. Cancellation
    /// propagates.
    private func readActivity(
        of candidate: WorkoutArchiveCandidate,
        from archive: Archive,
        index: EntryIndex,
        existingWorkouts: [WorkoutSummary],
        batchHashes: inout Set<String>
    ) throws -> WorkoutBatchRead<ActivityRead> {
        let activityBytes: Data
        do {
            let rawBytes = try readEntry(
                path: candidate.archiveRelativePath,
                archive: archive,
                index: index,
                maxUncompressed: Int(policy.maxUncompressedEntryBytes)
            )
            activityBytes = candidate.format.isGzipWrapped ? try gzipDecoder.decode(rawBytes) : rawBytes
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .item(Self.failure(of: candidate, error))
        }

        let hash = ContentHasher.sha256Hex(of: activityBytes)
        if WorkoutArchiveCandidateBuilder.isAlreadyHeld(
            candidate,
            contentSHA256: hash,
            existingWorkouts: existingWorkouts,
            seenHashesInBatch: &batchHashes
        ) {
            return .item(.skipped)
        }
        return .parse(ActivityRead(candidate: candidate, bytes: activityBytes, hash: hash))
    }

    /// The parsed workout with the candidate's Strava metadata and
    /// provenance, or why it could not be parsed.
    private static func parsedWorkout(
        for candidate: WorkoutArchiveCandidate, activityBytes: Data, hash: String
    ) throws -> WorkoutBatchItem {
        let provenance = WorkoutImportProvenance(
            provider: .stravaBulkExport,
            providerActivityID: candidate.providerActivityID,
            contentSHA256: hash,
            originalFilename: (candidate.archiveRelativePath as NSString).lastPathComponent
        )

        let input = WorkoutImportInput(
            data: activityBytes,
            fileExtension: candidate.format.fileExtension,
            suggestedName: candidate.activityName
                ?? (candidate.archiveRelativePath as NSString).lastPathComponent,
            provenance: provenance
        )

        do {
            var parsed = try WorkoutImporterFactory.importWorkout(from: input)
            let meta = StravaActivityMetadataRow(
                activityID: candidate.providerActivityID,
                activityName: candidate.activityName,
                activityType: candidate.activityType,
                activityDate: candidate.activityDate,
                filename: candidate.archiveRelativePath
            )
            WorkoutArchiveMetadataApplier.apply(
                metadata: meta,
                to: &parsed,
                provenance: provenance,
                contentSHA256: hash
            )
            // Prefer provider activity name after parse.
            if let name = candidate.activityName, !name.isEmpty {
                parsed.metadata.name = name
            }
            return .workout(parsed)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return failure(of: candidate, error)
        }
    }

    private static func failure(of candidate: WorkoutArchiveCandidate, _ error: any Error) -> WorkoutBatchItem {
        .failed(.init(name: candidate.displayName, reason: error.localizedDescription))
    }

    // MARK: - Helpers

    /// The bytes of the entry at a path, within the per-entry limits: the
    /// declared sizes, the compression ratio, the bytes actually extracted
    /// and the checksum.
    private func readEntry(
        path: String,
        archive: Archive,
        index: EntryIndex,
        maxUncompressed: Int
    ) throws -> Data {
        guard let entry = index.value(at: path) else {
            throw WorkoutArchiveError.cannotOpenArchive(coreLocalized("Entry not found: \(path)"))
        }

        let compressed = Int64(entry.compressedSize)
        let uncompressed = Int64(entry.uncompressedSize)
        if compressed > policy.maxCompressedEntryBytes {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds compressed size limit")
            )
        }
        if uncompressed > Int64(maxUncompressed) {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds uncompressed size limit")
            )
        }
        if compressed > 0, uncompressed > 0 {
            let ratio = Double(uncompressed) / Double(compressed)
            if ratio > policy.maxCompressionRatio {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry compression ratio exceeds limit")
                )
            }
        }

        var data = Data()
        let reserve = min(maxUncompressed, max(Int(uncompressed), 0))
        if reserve > 0 {
            data.reserveCapacity(reserve)
        }
        // Bound growth even if declared uncompressed size is understated.
        do {
            let checksum = try archive.extract(entry, bufferSize: 65_536, skipCRC32: false) { chunk in
                guard data.count <= maxUncompressed,
                      chunk.count <= maxUncompressed - data.count
                else {
                    throw WorkoutArchiveError.cannotOpenArchive(
                        coreLocalized("Entry exceeds uncompressed size limit")
                    )
                }
                data.append(chunk)
            }
            guard checksum == entry.checksum else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry checksum does not match")
                )
            }
        } catch let error as WorkoutArchiveError {
            throw error
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.zipFailureDescription)
        }
        if data.count > maxUncompressed {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds uncompressed size limit")
            )
        }
        return data
    }
}
