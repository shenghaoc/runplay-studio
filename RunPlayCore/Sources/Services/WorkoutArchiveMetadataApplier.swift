import Foundation

/// Applies secondary archive CSV metadata onto a parsed activity workout.
///
/// Route geometry, timestamps, laps, sensors, and analysis remain canonical
/// from the activity file. CSV may improve display name, provenance, and
/// provide a start-date fallback.
public enum WorkoutArchiveMetadataApplier {

    public static func apply(
        metadata: StravaActivityMetadataRow?,
        to workout: inout RunWorkout,
        provenance: WorkoutImportProvenance,
        contentSHA256: String?
    ) {
        var provenance = provenance
        if let contentSHA256 {
            provenance.contentSHA256 = contentSHA256.lowercased()
        }
        if let id = metadata?.activityID, !id.isEmpty {
            provenance.providerActivityID = id
        }
        if let filename = metadata?.filename, !filename.isEmpty {
            provenance.originalFilename = (filename as NSString).lastPathComponent
        }
        workout.importProvenance = provenance

        if let name = metadata?.activityName, !name.isEmpty {
            let current = workout.metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Replace empty or filename-derived generic names.
            if current.isEmpty
                || current == provenance.originalFilename
                || current == (provenance.originalFilename as NSString?)?.deletingPathExtension
            {
                workout.metadata.name = name
            } else if looksLikeFilename(current) {
                workout.metadata.name = name
            }
        }

        // Date: only fill missing start date from CSV; never overwrite a trustworthy route time.
        if workout.metadata.startDate == nil, let csvDate = metadata?.activityDate {
            workout.metadata.startDate = csvDate
        }
    }

    private static func looksLikeFilename(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".fit")
            || lower.hasSuffix(".gpx")
            || lower.hasSuffix(".tcx")
            || lower.hasSuffix(".gz")
            || lower.allSatisfy { $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

/// Builds candidates from metadata rows and the index of an archive.
public enum WorkoutArchiveCandidateBuilder {

    /// The declared sizes of one archive entry, in bytes.
    public typealias EntrySizes = (compressed: Int64, uncompressed: Int64)

    /// One candidate per metadata row, in row order, up to the candidate
    /// limit. `sizes` gives the declared sizes of an indexed entry.
    public static func buildCandidates<Entry>(
        metadataRows: [StravaActivityMetadataRow],
        pathIndex: WorkoutArchivePathValidator.PathIndex<Entry>,
        sizes: (Entry) -> EntrySizes,
        existingWorkouts: [WorkoutSummary],
        policy: WorkoutArchiveSecurityPolicy = .default
    ) -> [WorkoutArchiveCandidate] {
        let existingProviderIDs = Set(existingWorkouts.compactMap { stravaID(of: $0.importProvenance) })

        var seenProviderIDs = Set<String>()
        var readyBytes = Int64.zero
        var candidates: [WorkoutArchiveCandidate] = []

        for row in metadataRows {
            if candidates.count >= policy.maxCandidateActivityCount {
                break
            }

            var state = pathState(for: row, pathIndex: pathIndex, sizes: sizes)
            switch StravaActivityTypePolicy.classify(row.activityType) {
            case .unsupported, .unknown:
                // Whatever its file is like, an activity that is not a run is
                // in none of the counts.
                state.status = .unsupportedActivityType
            case .running, .walkOrHike:
                if state.status == .ready, state.format == .unsupported {
                    state.status = .unsupportedFormat
                }
                // A provider activity ID seen earlier in this archive, or
                // already imported, makes the row a duplicate. The import tells
                // a duplicate from a conflict by the content hash.
                if let pid = row.activityID, !pid.isEmpty,
                   !seenProviderIDs.insert(pid).inserted || existingProviderIDs.contains(pid) {
                    state.status = .duplicate
                }
            }
            applySizeLimits(policy, readyBytes: &readyBytes, to: &state)

            candidates.append(WorkoutArchiveCandidate(
                // A provider ID is metadata, not a row identity: exports can
                // contain duplicate provider IDs.
                id: "row:\(row.rowIndex):\(state.archivePath)",
                archiveRelativePath: state.archivePath,
                providerActivityID: row.activityID,
                activityName: row.activityName,
                activityType: row.activityType,
                activityDate: row.activityDate,
                format: state.format,
                status: state.status,
                archiveOrder: candidates.count
            ))
        }
        return candidates
    }

    /// One metadata row's candidate as its checks resolve it.
    private struct RowState {
        var archivePath = ""
        var format: WorkoutArchiveActivityFormat = .unsupported
        var status: WorkoutArchiveCandidateStatus = .ready
        var sizes: EntrySizes?
    }

    /// The row's archive path, format and sizes from its filename match. An
    /// ambiguous match is unsafe; a filename not in the archive, or no
    /// filename, is a missing activity file.
    private static func pathState<Entry>(
        for row: StravaActivityMetadataRow,
        pathIndex: WorkoutArchivePathValidator.PathIndex<Entry>,
        sizes: (Entry) -> EntrySizes
    ) -> RowState {
        var state = RowState()
        guard let filename = row.filename, !filename.isEmpty else {
            state.status = .missingActivityFile
            return state
        }
        switch WorkoutArchivePathValidator.matchPath(filename, index: pathIndex) {
        case .exact(let path), .caseInsensitive(let path):
            state.archivePath = path
            state.format = WorkoutArchiveActivityFormat.detect(fromPath: path)
            state.sizes = pathIndex.exact[path].map(sizes)
        case .ambiguous:
            state.archivePath = filename
            state.status = .unsafeArchiveEntry
        case .none:
            state.archivePath = filename
            state.format = WorkoutArchiveActivityFormat.detect(fromPath: filename)
            state.status = .missingActivityFile
        }
        return state
    }

    /// Size limits: a ready row whose compressed size, declared uncompressed
    /// size or compression ratio exceeds the policy exceeds the resource
    /// limit. So does a ready row that takes the declared sizes of the ready
    /// rows before it past the total for one archive.
    private static func applySizeLimits(
        _ policy: WorkoutArchiveSecurityPolicy, readyBytes: inout Int64, to state: inout RowState
    ) {
        guard state.status == .ready, let sizes = state.sizes else { return }
        let ratioExceeded = sizes.compressed > 0 && sizes.uncompressed > 0
            && Double(sizes.uncompressed) / Double(sizes.compressed) > policy.maxCompressionRatio
        guard sizes.compressed <= policy.maxCompressedEntryBytes,
              sizes.uncompressed <= policy.maxUncompressedEntryBytes,
              !ratioExceeded,
              policy.maxTotalCandidateUncompressedBytes >= readyBytes,
              sizes.uncompressed <= policy.maxTotalCandidateUncompressedBytes - readyBytes
        else {
            state.status = .exceedsResourceLimit
            return
        }
        readyBytes += sizes.uncompressed
    }

    /// Whether the library or an earlier candidate of this import holds the
    /// candidate's content, or the library holds its provider activity ID.
    /// Known once the content hash is.
    static func isAlreadyHeld(
        _ candidate: WorkoutArchiveCandidate,
        contentSHA256: String,
        existingWorkouts: [WorkoutSummary],
        seenHashesInBatch: inout Set<String>
    ) -> Bool {
        let hash = contentSHA256.lowercased()
        if !seenHashesInBatch.insert(hash).inserted {
            return true
        }
        return existingWorkouts.contains { workout in
            let provenance = workout.importProvenance
            if provenance?.contentSHA256?.lowercased() == hash {
                return true
            }
            guard let pid = candidate.providerActivityID else { return false }
            return stravaID(of: provenance) == pid
        }
    }

    /// The activity ID to compare with a Strava one. A Garmin ID is as long,
    /// so an equal one names another activity.
    private static func stravaID(of provenance: WorkoutImportProvenance?) -> String? {
        provenance?.provider == .garminConnect ? nil : provenance?.providerActivityID
    }
}
