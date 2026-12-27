import Foundation

// MARK: - Status

/// What a scan found for one activity of an archive.
public enum WorkoutArchiveCandidateStatus: Hashable, Sendable {
    case ready
    case duplicate
    case unsupportedActivityType
    case unsupportedFormat
    case missingActivityFile
    case unsafeArchiveEntry
    case exceedsResourceLimit
}

// MARK: - Format

/// Activity file format detected inside an archive entry.
public enum WorkoutArchiveActivityFormat: Hashable, Sendable {
    case fit
    case gpx
    case tcx
    case fitGzip
    case gpxGzip
    case tcxGzip
    case unsupported

    public var fileExtension: String {
        switch self {
        case .fit: return "fit"
        case .gpx: return "gpx"
        case .tcx: return "tcx"
        case .fitGzip: return "fit"
        case .gpxGzip: return "gpx"
        case .tcxGzip: return "tcx"
        case .unsupported: return ""
        }
    }

    public var isGzipWrapped: Bool {
        switch self {
        case .fitGzip, .gpxGzip, .tcxGzip: return true
        default: return false
        }
    }

    /// Detect format from a normalized archive-relative path, in any letter case.
    public static func detect(fromPath path: String) -> WorkoutArchiveActivityFormat {
        let lower = path.lowercased()
        if lower.hasSuffix(".fit.gz") { return .fitGzip }
        if lower.hasSuffix(".gpx.gz") { return .gpxGzip }
        if lower.hasSuffix(".tcx.gz") { return .tcxGzip }
        if lower.hasSuffix(".fit") { return .fit }
        if lower.hasSuffix(".gpx") { return .gpx }
        if lower.hasSuffix(".tcx") { return .tcx }
        return .unsupported
    }
}

// MARK: - Candidate

/// One activity discovered inside a bulk-export archive.
public struct WorkoutArchiveCandidate: Identifiable, Hashable, Sendable {
    public let id: String
    public var archiveRelativePath: String
    public var providerActivityID: String?
    public var activityName: String?
    public var activityType: String?
    public var activityDate: Date?
    public var format: WorkoutArchiveActivityFormat
    public var status: WorkoutArchiveCandidateStatus
    /// Archive-row order for deterministic import ordering.
    public var archiveOrder: Int

    public init(
        id: String,
        archiveRelativePath: String,
        providerActivityID: String? = nil,
        activityName: String? = nil,
        activityType: String? = nil,
        activityDate: Date? = nil,
        format: WorkoutArchiveActivityFormat = .unsupported,
        status: WorkoutArchiveCandidateStatus = .ready,
        archiveOrder: Int = 0
    ) {
        self.id = id
        self.archiveRelativePath = archiveRelativePath
        self.providerActivityID = providerActivityID
        self.activityName = activityName
        self.activityType = activityType
        self.activityDate = activityDate
        self.format = format
        self.status = status
        self.archiveOrder = archiveOrder
    }

    public var displayName: String {
        if let activityName, !activityName.isEmpty { return activityName }
        if !archiveRelativePath.isEmpty {
            return (archiveRelativePath as NSString).lastPathComponent
        }
        return providerActivityID ?? coreLocalized("Activity")
    }
}

// MARK: - Scan result

/// Result of a lightweight archive scan before the import.
public struct WorkoutArchiveScanResult: Hashable, Sendable {
    public var candidates: [WorkoutArchiveCandidate]
    public var isRecognizedStravaExport: Bool

    public init(
        candidates: [WorkoutArchiveCandidate] = [],
        isRecognizedStravaExport: Bool = false
    ) {
        self.candidates = candidates
        self.isRecognizedStravaExport = isRecognizedStravaExport
    }

    /// The candidates an import adds, in archive order.
    public var newRuns: [WorkoutArchiveCandidate] {
        candidates.filter { $0.status == .ready }.sorted { $0.archiveOrder < $1.archiveOrder }
    }

    public var counts: WorkoutBatchScanCounts {
        var counts = WorkoutBatchScanCounts()
        for candidate in candidates {
            switch candidate.status {
            case .ready: counts.newCount += 1
            case .duplicate: counts.alreadyImportedCount += 1
            case .unsupportedActivityType: break
            case .unsupportedFormat, .missingActivityFile, .unsafeArchiveEntry, .exceedsResourceLimit:
                counts.unreadableCount += 1
            }
        }
        return counts
    }
}
