import Foundation
import ZIPFoundation

/// Scans a bulk-export archive for importable activity candidates.
public protocol WorkoutArchiveScanning: Sendable {
    /// Whether the archive holds an activities.csv, the table of a Strava bulk
    /// export. Reads the entry list only. Throws when the file is no archive.
    func containsActivityTable(archiveAt url: URL) async throws -> Bool

    func scanArchive(
        at url: URL,
        existingWorkouts: [WorkoutSummary],
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void
    ) async throws -> WorkoutArchiveScanResult
}

/// Imports selected archive candidates into staged workouts via the library actor.
public protocol WorkoutArchiveImporting: Sendable {
    /// `elevationCorrection`, when present, corrects each activity's elevation
    /// before it is staged; a failed correction never fails the activity.
    func importCandidates(
        _ selection: WorkoutBatchImportSelection,
        from archiveURL: URL,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection?,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void
    ) async throws -> WorkoutBatchImportReport
}

/// Errors raised by archive open / recognition.
enum WorkoutArchiveError: Error, LocalizedError, Equatable, Sendable {
    case archiveTooLarge
    case cannotOpenArchive(String)
    case notSupportedExport
    case tooManyEntries
    case cancelled
    case batchConflict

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
        case .batchConflict:
            return coreLocalized("Another library change is already in progress.")
        }
    }
}

/// Actor that owns ZIP access, GZIP unwrap, hashing, and activity parsing.
///
/// Never runs on the main actor. Does not extract the full archive to disk.
public actor StravaArchiveService: WorkoutArchiveScanning, WorkoutArchiveImporting {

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

    public func containsActivityTable(archiveAt url: URL) async throws -> Bool {
        try entryInventory(of: openArchive(at: url)).activitiesCSVPath != nil
    }

    public func scanArchive(
        at url: URL,
        existingWorkouts: [WorkoutSummary],
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutArchiveScanResult {
        await progress(WorkoutBatchImportProgress(phase: .openingArchive))
        try Task.checkCancellation()

        let archive = try openArchive(at: url)

        await progress(WorkoutBatchImportProgress(phase: .scanningEntries))

        let inventory = try entryInventory(of: archive)
        let entryPaths = inventory.entryPaths
        let entrySizes = inventory.entrySizes
        let entryCount = inventory.entryCount
        let ignored = inventory.ignoredCount
        let unsafeCount = inventory.unsafeCount

        await progress(WorkoutBatchImportProgress(phase: .readingMetadata))

        let entryIndex = try makeEntryIndex(for: archive)
        let (metadataTable, metadataFound) = try stravaMetadata(
            at: inventory.activitiesCSVPath, entrySizes: entrySizes, archive: archive, entryIndex: entryIndex
        )

        // Conservative recognition: need activities.csv with rows AND/OR mapped activity files.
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

        await progress(WorkoutBatchImportProgress(
            phase: .awaitingSelection,
            totalCount: built.candidates.count
        ))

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

            // Skip directories.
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
                // Malformed CSV → not a supported export if we cannot parse it.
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

    public func importCandidates(
        _ selection: WorkoutBatchImportSelection,
        from archiveURL: URL,
        existingWorkouts: [WorkoutSummary],
        storeActor: WorkoutLibraryStoreActor,
        elevationCorrection: DEMImportElevationCorrection? = nil,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void = { _ in }
    ) async throws -> WorkoutBatchImportReport {
        try Task.checkCancellation()
        await progress(WorkoutBatchImportProgress(
            phase: .importing,
            totalCount: selection.selectedCandidates.count
        ))

        let archive: Archive
        guard archiveURL.isFileURL else {
            throw WorkoutArchiveError.cannotOpenArchive(
                coreLocalized("Only local file URLs are supported")
            )
        }

        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw WorkoutArchiveError.cannotOpenArchive(error.localizedDescription)
        }
        let entryIndex = try makeEntryIndex(for: archive)
        try validateSelectedCandidateLimit(
            selection.selectedCandidates,
            entryIndex: entryIndex
        )

        let batch: WorkoutLibraryBatchToken
        do {
            batch = try await storeActor.beginBatchImport()
        } catch {
            throw WorkoutArchiveError.batchConflict
        }

        var tally = BatchImportTally(
            totalCount: selection.selectedCandidates.count,
            seenHashes: Set(existingWorkouts.compactMap { $0.importProvenance?.contentSHA256?.lowercased() })
        )

        do {
            try await stageInSelectionOrder(
                selection.selectedCandidates,
                from: ArchiveSource(archive: archive, entryIndex: entryIndex, existingWorkouts: existingWorkouts),
                into: (storeActor, batch),
                elevationCorrection: elevationCorrection,
                tally: &tally,
                progress: progress
            )
            let items = tally.items
            let stagedSummaries = tally.stagedSummaries
            let completed = tally.completed
            let skipped = tally.skipped
            let failed = tally.failed

            // Determine selection: newest by start date, then stage order.
            let selectedID = Self.selectNewest(stagedSummaries)

            await progress(WorkoutBatchImportProgress(
                phase: .committing,
                completedCount: completed,
                totalCount: selection.selectedCandidates.count,
                stagedCount: stagedSummaries.count,
                skippedCount: skipped,
                failedCount: failed
            ))

            if stagedSummaries.isEmpty {
                await storeActor.rollbackBatchImport(batch)
                await progress(WorkoutBatchImportProgress(phase: .completed))
                return WorkoutBatchImportReport(
                    items: items,
                    importedWorkoutIDs: [],
                    selectedWorkoutID: nil,
                    wasCancelled: false,
                    commitFailed: false
                )
            }

            let committedIDs: [UUID]
            do {
                committedIDs = try await storeActor.commitBatchImport(
                    batch,
                    selectedWorkoutID: selectedID
                )
            } catch is CancellationError {
                // The commit refuses a cancelled task before saving anything, so
                // this is a cancellation, handled below, not a failed commit.
                throw CancellationError()
            } catch {
                await storeActor.rollbackBatchImport(batch)
                return WorkoutBatchImportReport(
                    items: items,
                    importedWorkoutIDs: [],
                    selectedWorkoutID: nil,
                    wasCancelled: false,
                    commitFailed: true,
                    errorMessage: error.localizedDescription
                )
            }

            await progress(WorkoutBatchImportProgress(
                phase: .completed,
                completedCount: completed,
                totalCount: selection.selectedCandidates.count,
                stagedCount: committedIDs.count,
                skippedCount: skipped,
                failedCount: failed
            ))

            return WorkoutBatchImportReport(
                items: items,
                importedWorkoutIDs: committedIDs,
                selectedWorkoutID: selectedID,
                wasCancelled: false,
                commitFailed: false
            )
        } catch is CancellationError {
            await storeActor.rollbackBatchImport(batch)
            await progress(WorkoutBatchImportProgress(phase: .cancelled))
            return WorkoutBatchImportReport(
                items: tally.items,
                importedWorkoutIDs: [],
                selectedWorkoutID: nil,
                wasCancelled: true
            )
        } catch {
            await storeActor.rollbackBatchImport(batch)
            throw error
        }
    }

    // MARK: - Preparing one candidate

    /// Why one selected candidate is not staged: its result item, and
    /// whether it counts as skipped rather than failed.
    private struct CandidateRejection: Error, Sendable {
        let item: WorkoutBatchImportItemResult
        let isSkip: Bool
    }

    /// The archive that a batch import reads, with the library it imports into.
    private struct ArchiveSource {
        let archive: Archive
        let entryIndex: ArchiveEntryIndex
        let existingWorkouts: [WorkoutSummary]
    }

    /// Counts and results of one batch import, in selection order.
    private struct BatchImportTally {
        let totalCount: Int
        /// Content already in the library or staged by this import.
        var seenHashes: Set<String>
        var batchHashes = Set<String>()
        var items: [WorkoutBatchImportItemResult] = []
        /// Lightweight staged metadata only — full workouts are released after stage.
        var stagedSummaries: [(id: UUID, startDate: Date?)] = []
        var completed = 0
        var failed = 0
        var skipped = 0

        func progress(_ phase: WorkoutBatchImportPhase, filename: String?) -> WorkoutBatchImportProgress {
            WorkoutBatchImportProgress(
                phase: phase,
                completedCount: completed,
                totalCount: totalCount,
                currentFilename: filename,
                stagedCount: stagedSummaries.count,
                skippedCount: skipped,
                failedCount: failed
            )
        }

        mutating func record(_ rejection: CandidateRejection) {
            if rejection.isSkip {
                skipped += 1
            } else {
                failed += 1
            }
            items.append(rejection.item)
        }
    }

    /// One selected candidate after its file is read: rejected, or its
    /// activity bytes and content hash.
    private enum CandidateRead: Sendable {
        case rejected(CandidateRejection)
        case read(WorkoutArchiveCandidate, bytes: Data, hash: String)
    }

    /// Candidates parsed at the same time: the policy's `parsingConcurrency`,
    /// and no more than the processors in use. Parsing is most of an import;
    /// staging stays serial on the store actor. The bound also caps the
    /// activity files and parsed workouts held at once. With a bound of one
    /// the import is serial.
    public nonisolated var parseWindow: Int {
        max(1, min(policy.parsingConcurrency, ProcessInfo.processInfo.activeProcessorCount))
    }

    /// Reads the selected candidates in order, parses up to `parseWindow` of
    /// them at a time, and stages them in selection order, so the items, the
    /// progress and the staged order are those of a serial import.
    private func stageInSelectionOrder(
        _ candidates: [WorkoutArchiveCandidate],
        from source: ArchiveSource,
        into store: (actor: WorkoutLibraryStoreActor, batch: WorkoutLibraryBatchToken),
        elevationCorrection: DEMImportElevationCorrection?,
        tally: inout BatchImportTally,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: (Int, Result<RunWorkout, CandidateRejection>?).self) { group in
            var nextRead = 0
            var reads: [Int: CandidateRead] = [:]
            var parsed: [Int: Result<RunWorkout, CandidateRejection>?] = [:]
            let parseWindow = parseWindow
            for index in candidates.indices {
                try Task.checkCancellation()
                // Reported before this candidate is waited for, as a serial
                // import reports it before it reads the file.
                tally.completed += 1
                await progress(tally.progress(.importing, filename: candidates[index].displayName))
                while nextRead < candidates.count, nextRead < index + parseWindow {
                    let read = try readCandidate(candidates[nextRead], from: source, batchHashes: &tally.batchHashes)
                    reads[nextRead] = read
                    group.addTask(name: "parseArchiveActivity") { [nextRead] in (nextRead, try Self.parse(read)) }
                    nextRead += 1
                }
                while parsed[index] == nil, let (finished, result) = try await group.next() {
                    parsed[finished] = .some(result)
                }
                guard let read = reads.removeValue(forKey: index) else { continue }
                let result = parsed.removeValue(forKey: index) ?? nil
                try await stage(read, result, into: store, elevationCorrection: elevationCorrection, tally: &tally, progress: progress)
            }
        }
    }

    /// Records one candidate in selection order and stages its workout.
    private func stage(
        _ read: CandidateRead,
        _ result: Result<RunWorkout, CandidateRejection>?,
        into store: (actor: WorkoutLibraryStoreActor, batch: WorkoutLibraryBatchToken),
        elevationCorrection: DEMImportElevationCorrection?,
        tally: inout BatchImportTally,
        progress: @Sendable (WorkoutBatchImportProgress) async -> Void
    ) async throws {
        let candidate: WorkoutArchiveCandidate
        let hash: String
        switch read {
        case .rejected(let rejection):
            return tally.record(rejection)
        case .read(let readCandidate, _, let readHash):
            (candidate, hash) = (readCandidate, readHash)
        }
        if tally.seenHashes.contains(hash) {
            return tally.record(CandidateRejection(
                item: Self.item(
                    for: candidate,
                    status: .duplicate,
                    detail: coreLocalized("Already imported (identical file content)")
                ),
                isSkip: true
            ))
        }
        var workout: RunWorkout
        switch result {
        case .failure(let rejection):
            return tally.record(rejection)
        case .success(let parsedWorkout):
            workout = parsedWorkout
        case nil:
            return
        }

        let elevationRecord = try elevationCorrection?.apply(to: &workout, isCancelled: { Task.isCancelled })
        await progress(tally.progress(.staging, filename: candidate.displayName))

        do {
            let startDate = workout.metadata.startDate
            let workoutID = workout.id
            let displayName = workout.displayName
            try await store.actor.stageWorkout(workout, in: store.batch)
            // Release the full workout; retain only selection metadata.
            tally.stagedSummaries.append((id: workoutID, startDate: startDate))
            tally.seenHashes.insert(hash)
            tally.items.append(WorkoutBatchImportItemResult(
                candidateID: candidate.id,
                archiveRelativePath: candidate.archiveRelativePath,
                activityName: displayName,
                status: .ready,
                detail: nil,
                importedWorkoutID: workoutID,
                elevationCorrection: elevationRecord
            ))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            tally.failed += 1
            tally.items.append(WorkoutBatchImportItemResult(
                candidateID: candidate.id,
                archiveRelativePath: candidate.archiveRelativePath,
                activityName: candidate.activityName,
                status: .parseFailed,
                detail: error.localizedDescription
            ))
        }
    }

    /// Reads, unwraps and deduplicates one selected candidate, in selection
    /// order. A candidate that is skipped or fails is returned as rejected, in
    /// the order the checks run; cancellation propagates. Content already in
    /// the library is checked when the candidate is staged.
    private func readCandidate(
        _ candidate: WorkoutArchiveCandidate,
        from source: ArchiveSource,
        batchHashes: inout Set<String>
    ) throws -> CandidateRead {
        do {
            return try readActivity(of: candidate, from: source, batchHashes: &batchHashes)
        } catch let rejection as CandidateRejection {
            return .rejected(rejection)
        }
    }

    /// The workout parsed from a read candidate, its rejection, or nil for a
    /// candidate rejected before parsing. Runs outside the actor.
    private static func parse(_ read: CandidateRead) throws -> Result<RunWorkout, CandidateRejection>? {
        guard case .read(let candidate, let bytes, let hash) = read else { return nil }
        do {
            return .success(try parsedWorkout(for: candidate, activityBytes: bytes, hash: hash))
        } catch let rejection as CandidateRejection {
            return .failure(rejection)
        }
    }

    private func readActivity(
        of candidate: WorkoutArchiveCandidate,
        from source: ArchiveSource,
        batchHashes: inout Set<String>
    ) throws -> CandidateRead {
        // Skip non-ready statuses that may have been force-selected.
        if candidate.status == .providerConflict
            || (candidate.status == .duplicate
                && candidate.statusDetail
                    == WorkoutArchiveCandidateBuilder.duplicateProviderActivityIDWithinArchiveDetail)
        {
            throw CandidateRejection(
                item: Self.item(for: candidate, status: candidate.status, detail: candidate.statusDetail),
                isSkip: true
            )
        }

        guard candidate.format != .unsupported,
              !candidate.archiveRelativePath.isEmpty else {
            throw CandidateRejection(
                item: Self.item(
                    for: candidate,
                    status: .missingActivityFile,
                    detail: candidate.statusDetail ?? coreLocalized("Missing activity file")
                ),
                isSkip: false
            )
        }

        let activityBytes = try activityBytes(for: candidate, archive: source.archive, entryIndex: source.entryIndex)

        let hash = ContentHasher.sha256Hex(of: activityBytes)
        let refined = WorkoutArchiveCandidateBuilder.refineStatus(
            for: candidate,
            contentSHA256: hash,
            existingWorkouts: source.existingWorkouts,
            seenHashesInBatch: &batchHashes
        )
        if refined.0 == .duplicate || refined.0 == .providerConflict {
            throw CandidateRejection(
                item: Self.item(for: candidate, status: refined.0, detail: refined.1),
                isSkip: true
            )
        }
        return .read(candidate, bytes: activityBytes, hash: hash)
    }

    /// The candidate's activity file, with one GZIP layer removed when the
    /// format is wrapped. A read or decode error is a parse failure.
    private func activityBytes(
        for candidate: WorkoutArchiveCandidate, archive: Archive, entryIndex: ArchiveEntryIndex
    ) throws -> Data {
        let rawBytes: Data
        do {
            rawBytes = try readEntry(
                path: candidate.archiveRelativePath,
                archive: archive,
                entryIndex: entryIndex,
                maxUncompressed: Int(policy.maxUncompressedEntryBytes)
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CandidateRejection(
                item: Self.item(for: candidate, status: .parseFailed, detail: error.localizedDescription),
                isSkip: false
            )
        }

        // Decompress one GZIP layer when needed.
        do {
            if candidate.format.isGzipWrapped {
                return try gzipDecoder.decode(rawBytes)
            } else {
                return rawBytes
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CandidateRejection(
                item: Self.item(for: candidate, status: .parseFailed, detail: error.localizedDescription),
                isSkip: false
            )
        }
    }

    /// The parsed workout with the candidate's Strava metadata and
    /// provenance. A missing-data import error has no GPS route; any other
    /// error is a parse failure.
    private static func parsedWorkout(
        for candidate: WorkoutArchiveCandidate, activityBytes: Data, hash: String
    ) throws -> RunWorkout {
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
            return parsed
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as WorkoutImportError {
            let status: WorkoutArchiveCandidateStatus
            switch error {
            case .missingData:
                status = .noGPSRoute
            default:
                status = .parseFailed
            }
            throw CandidateRejection(
                item: Self.item(for: candidate, status: status, detail: error.localizedDescription),
                isSkip: false
            )
        } catch {
            throw CandidateRejection(
                item: Self.item(for: candidate, status: .parseFailed, detail: error.localizedDescription),
                isSkip: false
            )
        }
    }

    private static func item(
        for candidate: WorkoutArchiveCandidate, status: WorkoutArchiveCandidateStatus, detail: String?
    ) -> WorkoutBatchImportItemResult {
        WorkoutBatchImportItemResult(
            candidateID: candidate.id,
            archiveRelativePath: candidate.archiveRelativePath,
            activityName: candidate.activityName,
            status: status,
            detail: detail
        )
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

    private static func selectNewest(
        _ staged: [(id: UUID, startDate: Date?)]
    ) -> UUID? {
        guard !staged.isEmpty else { return nil }
        let sorted = staged.sorted { a, b in
            let da = a.startDate ?? .distantPast
            let db = b.startDate ?? .distantPast
            if da != db { return da > db }
            return a.id.uuidString > b.id.uuidString
        }
        return sorted.first?.id
    }
}
