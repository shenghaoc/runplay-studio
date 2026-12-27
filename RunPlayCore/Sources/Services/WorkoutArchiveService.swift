import Foundation
import ZIPFoundation

/// Errors raised by archive open / recognition.
enum WorkoutArchiveError: Error, LocalizedError, Equatable, Sendable {
    case archiveTooLarge
    case cannotOpenArchive(String)
    case notSupportedExport
    case tooManyEntries
    case cancelled

    var errorDescription: String? {
        switch self {
        case .archiveTooLarge:
            return coreLocalized("This archive exceeds the maximum supported size.")
        case .cannotOpenArchive(let detail):
            return coreLocalized("Could not open the archive. \(detail)")
        case .notSupportedExport:
            return coreLocalized("This ZIP does not appear to be a supported Strava bulk export.")
        case .tooManyEntries:
            return coreLocalized("This archive has too many entries to process safely.")
        case .cancelled:
            return coreLocalized("Archive operation was cancelled.")
        }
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
        try entryInventory(of: openArchive(at: url)).activitiesCSVPath != nil
    }

    public func scanArchive(
        at url: URL,
        existingWorkouts: [WorkoutSummary]
    ) async throws -> WorkoutArchiveScanResult {
        try Task.checkCancellation()

        let archive = try openArchive(at: url)

        let inventory = try entryInventory(of: archive)
        let entryPaths = inventory.entryPaths
        let entrySizes = inventory.entrySizes
        let entryCount = inventory.entryCount
        let ignored = inventory.ignoredCount
        let unsafeCount = inventory.unsafeCount

        let entryIndex = try makeEntryIndex(for: archive)
        let (metadataTable, metadataFound) = try stravaMetadata(
            at: inventory.activitiesCSVPath, entrySizes: entrySizes, archive: archive, entryIndex: entryIndex
        )

        // An activities.csv with rows, and either a row that names an entry of
        // the archive or any supported activity file.
        let activityFiles = entryPaths.filter {
            WorkoutArchiveActivityFormat.detect(fromPath: $0) != .unsupported
        }
        let recognized = metadataFound
            && !metadataTable.rows.isEmpty
            && (Self.hasMappedRows(metadataTable, entryPaths: entryPaths) || !activityFiles.isEmpty)

        let estimatedTotalSourceBytes = activityFiles.reduce(Int64.zero) { partial, path in
            let size = entrySizes[path]?.uncompressed ?? entrySizes[path]?.compressed ?? 0
            let (sum, overflow) = partial.addingReportingOverflow(size)
            return overflow ? .max : sum
        }
        var diagnostics = WorkoutArchiveScanDiagnostics(
            archiveName: url.lastPathComponent,
            entryCount: entryCount,
            ignoredEntryCount: ignored,
            unsafeEntryCount: unsafeCount,
            metadataCSVFound: metadataFound,
            metadataFilenameColumnPresent: metadataTable.hasFilenameColumn,
            estimatedTotalSourceBytes: estimatedTotalSourceBytes
        )

        if !recognized {
            return WorkoutArchiveScanResult(
                candidates: [],
                diagnostics: diagnostics,
                isRecognizedStravaExport: false,
                rejectionMessage: coreLocalized("This ZIP does not appear to be a supported Strava bulk export.")
            )
        }

        var built = WorkoutArchiveCandidateBuilder.buildCandidates(
            metadataRows: metadataTable.rows,
            entryPaths: entryPaths,
            entrySizes: entrySizes,
            existingWorkouts: existingWorkouts,
            hasFilenameColumn: metadataTable.hasFilenameColumn,
            policy: policy
        )
        let totalLimitRejected = enforceTotalCandidateLimit(on: &built.candidates)
        diagnostics.warnings.append(contentsOf: built.diagnosticsExtras)
        if totalLimitRejected > 0 {
            diagnostics.warnings.append(
                coreLocalized("\(totalLimitRejected) candidates exceed the total archive import size limit.")
            )
        }
        if !metadataTable.hasFilenameColumn {
            diagnostics.warnings.append(
                coreLocalized("Filename column missing; metadata matching and deduplication are less complete.")
            )
        }

        return WorkoutArchiveScanResult(
            candidates: built.candidates,
            diagnostics: diagnostics,
            isRecognizedStravaExport: true,
            rejectionMessage: nil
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

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize > policy.maxArchiveFileBytes {
            throw WorkoutArchiveError.archiveTooLarge
        }

        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.localizedDescription)
        }
    }

    /// The regular, safe, non-ignored entries of an archive with their
    /// sizes, the ignored and unsafe entry counts, and the shallowest
    /// activities.csv.
    private struct EntryInventory {
        var entryPaths: [String] = []
        var entrySizes: [String: (compressed: Int64?, uncompressed: Int64?)] = [:]
        var ignoredCount = 0
        var unsafeCount = 0
        var entryCount = 0
        var activitiesCSVPath: String?
    }

    private func entryInventory(of archive: Archive) throws -> EntryInventory {
        var inventory = EntryInventory()
        var seenNormalizedPaths = Set<String>()

        for entry in archive {
            inventory.entryCount += 1
            if inventory.entryCount > policy.maxEntryCount {
                throw WorkoutArchiveError.tooManyEntries
            }
            if inventory.entryCount % policy.cancellationCheckStride == 0 {
                try Task.checkCancellation()
            }

            if entry.type == .directory {
                inventory.ignoredCount += 1
                continue
            }
            // Reject symlinks and special types.
            if entry.type != .file {
                inventory.unsafeCount += 1
                continue
            }

            let pathResult = WorkoutArchivePathValidator.validate(
                entry.path,
                maxLength: policy.maxPathLength
            )
            guard case .valid(let normalized) = pathResult else {
                inventory.unsafeCount += 1
                continue
            }

            if WorkoutArchivePathValidator.shouldIgnore(normalized) {
                inventory.ignoredCount += 1
                continue
            }

            // Nested zip is never extracted.
            if normalized.lowercased().hasSuffix(".zip") {
                inventory.ignoredCount += 1
                continue
            }

            if !seenNormalizedPaths.insert(normalized).inserted {
                // Keep both paths in the inventory so candidate matching marks
                // the entry ambiguous rather than importing an arbitrary one.
                inventory.unsafeCount += 1
            }

            let compressed = try checkedEntrySize(entry.compressedSize, label: .compressed)
            let uncompressed = try checkedEntrySize(entry.uncompressedSize, label: .uncompressed)
            inventory.entryPaths.append(normalized)
            inventory.entrySizes[normalized] = (compressed, uncompressed)

            // Locate activities.csv (any depth, optional root folder).
            let last = (normalized as NSString).lastPathComponent.lowercased()
            if last == "activities.csv" {
                // Prefer shallowest path if multiple.
                if inventory.activitiesCSVPath == nil
                    || normalized.split(separator: "/").count
                    < (inventory.activitiesCSVPath?.split(separator: "/").count ?? Int.max) {
                    inventory.activitiesCSVPath = normalized
                }
            }
        }
        return inventory
    }

    /// The parsed activities.csv and whether it parsed. An oversized CSV is
    /// refused; a malformed one is reported as not found.
    private func stravaMetadata(
        at activitiesCSVPath: String?,
        entrySizes: [String: (compressed: Int64?, uncompressed: Int64?)],
        archive: Archive,
        entryIndex: ArchiveEntryIndex
    ) throws -> (table: StravaActivityMetadataTable, found: Bool) {
        var metadataTable = StravaActivityMetadataTable()
        var metadataFound = false
        if let csvPath = activitiesCSVPath {
            let sizes = entrySizes[csvPath]
            if let uncompressed = sizes?.uncompressed, uncompressed > policy.maxMetadataCSVBytes {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("activities.csv exceeds size limit.")
                )
            }
            if let compressed = sizes?.compressed, compressed > policy.maxMetadataCSVBytes {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("activities.csv compressed size exceeds limit.")
                )
            }
            do {
                let data = try readEntry(
                    path: csvPath,
                    archive: archive,
                    entryIndex: entryIndex,
                    maxUncompressed: Int(policy.maxMetadataCSVBytes)
                )
                metadataTable = try csvParser.parseStravaActivitiesCSV(from: data)
                metadataFound = true
            } catch is CancellationError {
                throw WorkoutArchiveError.cancelled
            } catch WorkoutArchiveCSVError.cancelled {
                throw WorkoutArchiveError.cancelled
            } catch {
                metadataFound = false
            }
        }
        return (metadataTable, metadataFound)
    }

    /// Whether any metadata row names a file the archive holds.
    private static func hasMappedRows(_ metadataTable: StravaActivityMetadataTable, entryPaths: [String]) -> Bool {
        let pathIndex = WorkoutArchivePathValidator.PathIndex(entries: entryPaths)
        return metadataTable.rows.contains { row in
            guard let filename = row.filename, !filename.isEmpty else { return false }
            switch WorkoutArchivePathValidator.matchPath(filename, index: pathIndex) {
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
        let entryIndex = try makeEntryIndex(for: archive)
        try validateSelectedCandidateLimit(candidates, entryIndex: entryIndex)

        var batchHashes = Set<String>()
        return try await WorkoutBatchImport.run(
            count: candidates.count,
            unreadableInScanCount: scan.counts.unreadableCount,
            parseWindow: parseWindow,
            into: storeActor,
            elevationCorrection: elevationCorrection,
            progress: progress,
            read: { index in
                try self.readActivity(
                    of: candidates[index],
                    from: archive,
                    entryIndex: entryIndex,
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
        entryIndex: ArchiveEntryIndex,
        existingWorkouts: [WorkoutSummary],
        batchHashes: inout Set<String>
    ) throws -> WorkoutBatchRead<ActivityRead> {
        let activityBytes: Data
        do {
            let rawBytes = try readEntry(
                path: candidate.archiveRelativePath,
                archive: archive,
                entryIndex: entryIndex,
                maxUncompressed: Int(policy.maxUncompressedEntryBytes)
            )
            activityBytes = candidate.format.isGzipWrapped ? try gzipDecoder.decode(rawBytes) : rawBytes
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .item(Self.failure(of: candidate, error))
        }

        let hash = ContentHasher.sha256Hex(of: activityBytes)
        let refined = WorkoutArchiveCandidateBuilder.refineStatus(
            for: candidate,
            contentSHA256: hash,
            existingWorkouts: existingWorkouts,
            seenHashesInBatch: &batchHashes
        )
        if refined.0 == .duplicate || refined.0 == .providerConflict {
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

    /// One-pass index of archive entries for O(1) path lookups during import.
    private struct ArchiveEntryIndex {
        let byNormalizedPath: [String: Entry]
        let ambiguousNormalizedPaths: Set<String>
        let byLowercasedPath: [String: [Entry]]

        init(archive: Archive, policy: WorkoutArchiveSecurityPolicy) throws {
            var byNormalized: [String: Entry] = [:]
            var ambiguousNormalized = Set<String>()
            var byLower: [String: [Entry]] = [:]
            var entryCount = 0
            for entry in archive {
                entryCount += 1
                if entryCount > policy.maxEntryCount {
                    throw WorkoutArchiveError.tooManyEntries
                }
                if entryCount % policy.cancellationCheckStride == 0 {
                    try Task.checkCancellation()
                }
                guard entry.type == .file else { continue }
                guard case .valid(let normalized) = WorkoutArchivePathValidator.validate(
                    entry.path,
                    maxLength: policy.maxPathLength
                ) else {
                    continue
                }
                // A duplicate exact path is ambiguous; never let a later import
                // resolve it to whichever member happened to be indexed first.
                if byNormalized[normalized] != nil {
                    ambiguousNormalized.insert(normalized)
                    byNormalized.removeValue(forKey: normalized)
                } else if !ambiguousNormalized.contains(normalized) {
                    byNormalized[normalized] = entry
                }
                byLower[normalized.lowercased(), default: []].append(entry)
            }
            self.byNormalizedPath = byNormalized
            self.ambiguousNormalizedPaths = ambiguousNormalized
            self.byLowercasedPath = byLower
        }

        func entry(for path: String) -> Entry? {
            if ambiguousNormalizedPaths.contains(path) {
                return nil
            }
            if let exact = byNormalizedPath[path] {
                return exact
            }
            let matches = byLowercasedPath[path.lowercased()] ?? []
            return matches.count == 1 ? matches[0] : nil
        }
    }

    private func makeEntryIndex(for archive: Archive) throws -> ArchiveEntryIndex {
        try ArchiveEntryIndex(archive: archive, policy: policy)
    }

    /// Which declared size of an archive entry `checkedEntrySize` checks.
    private enum EntrySizeKind {
        case compressed
        case uncompressed
    }

    private func checkedEntrySize(_ size: UInt64, label: EntrySizeKind) throws -> Int64 {
        guard size <= UInt64(Int64.max) else {
            switch label {
            case .compressed:
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry compressed size exceeds the supported limit")
                )
            case .uncompressed:
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Entry uncompressed size exceeds the supported limit")
                )
            }
        }
        return Int64(size)
    }

    /// Mark default-importable scan candidates that would exceed the cumulative
    /// extraction budget. The same budget is revalidated on the reopened archive
    /// immediately before import.
    private func enforceTotalCandidateLimit(on candidates: inout [WorkoutArchiveCandidate]) -> Int {
        var total = Int64.zero
        var rejected = 0
        for index in candidates.indices where candidates[index].status.isImportableByDefault {
            let candidateSize = candidates[index].declaredUncompressedBytes
                ?? candidates[index].compressedBytes
                ?? 0
            guard candidateSize >= 0,
                  policy.maxTotalCandidateUncompressedBytes >= total,
                  candidateSize <= policy.maxTotalCandidateUncompressedBytes - total
            else {
                candidates[index].status = .exceedsResourceLimit
                candidates[index].statusDetail = coreLocalized("Total selected candidate size exceeds limit")
                candidates[index].isSelectedByDefault = false
                rejected += 1
                continue
            }
            total += candidateSize
        }
        return rejected
    }

    private func validateSelectedCandidateLimit(
        _ candidates: [WorkoutArchiveCandidate],
        entryIndex: ArchiveEntryIndex
    ) throws {
        var total = Int64.zero
        for candidate in candidates {
            guard candidate.format != .unsupported,
                  !candidate.archiveRelativePath.isEmpty,
                  let entry = entryIndex.entry(for: candidate.archiveRelativePath)
            else {
                continue
            }
            let uncompressed = try checkedEntrySize(entry.uncompressedSize, label: .uncompressed)
            guard uncompressed <= policy.maxUncompressedEntryBytes,
                  policy.maxTotalCandidateUncompressedBytes >= total,
                  uncompressed <= policy.maxTotalCandidateUncompressedBytes - total
            else {
                throw WorkoutArchiveError.cannotOpenArchive(
                    coreLocalized("Selected archive entries exceed the total size limit")
                )
            }
            total += uncompressed
        }
    }

    private func readEntry(
        path: String,
        archive: Archive,
        entryIndex: ArchiveEntryIndex,
        maxUncompressed: Int
    ) throws -> Data {
        guard let entry = entryIndex.entry(for: path) else {
            throw WorkoutArchiveError.cannotOpenArchive(coreLocalized("Entry not found: \(path)"))
        }

        guard entry.type == .file else {
            throw WorkoutArchiveError.cannotOpenArchive(coreLocalized("Unsupported entry type"))
        }

        let compressed = try checkedEntrySize(entry.compressedSize, label: .compressed)
        let uncompressed = try checkedEntrySize(entry.uncompressedSize, label: .uncompressed)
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
            throw WorkoutArchiveError.cannotOpenArchive(error.localizedDescription)
        }
        if data.count > maxUncompressed {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Entry exceeds uncompressed size limit")
            )
        }
        return data
    }
}
