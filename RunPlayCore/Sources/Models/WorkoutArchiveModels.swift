import Foundation

// MARK: - Status

/// Structured reason a candidate is or is not importable.
public enum WorkoutArchiveCandidateStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case ready
    case duplicate
    case possibleDuplicate
    case unsupportedActivityType
    case unsupportedFormat
    case missingActivityFile
    case invalidMetadata
    case unsafeArchiveEntry
    case exceedsResourceLimit
    case parseFailed
    case noGPSRoute
    case providerConflict

    public var isImportableByDefault: Bool {
        switch self {
        case .ready, .possibleDuplicate:
            return true
        case .duplicate, .unsupportedActivityType, .unsupportedFormat,
             .missingActivityFile, .invalidMetadata, .unsafeArchiveEntry,
             .exceedsResourceLimit, .parseFailed, .noGPSRoute, .providerConflict:
            return false
        }
    }

    public var userFacingSummary: String {
        switch self {
        case .ready: return coreLocalized("Ready")
        case .duplicate: return coreLocalized("Already imported")
        case .possibleDuplicate: return coreLocalized("Possible duplicate")
        case .unsupportedActivityType: return coreLocalized("Unsupported activity type")
        case .unsupportedFormat: return coreLocalized("Unsupported format")
        case .missingActivityFile: return coreLocalized("Missing activity file")
        case .invalidMetadata: return coreLocalized("Invalid metadata")
        case .unsafeArchiveEntry: return coreLocalized("Unsafe archive entry")
        case .exceedsResourceLimit: return coreLocalized("Exceeds resource limit")
        case .parseFailed: return coreLocalized("Could not parse")
        case .noGPSRoute: return coreLocalized("No GPS route")
        case .providerConflict: return coreLocalized("Conflicts with existing workout")
        }
    }
}

// MARK: - Format

/// Activity file format detected inside an archive entry.
public enum WorkoutArchiveActivityFormat: String, Codable, Hashable, Sendable, CaseIterable {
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

    public var displayName: String {
        switch self {
        case .fit: return "FIT"
        case .gpx: return "GPX"
        case .tcx: return "TCX"
        case .fitGzip: return "FIT.GZ"
        case .gpxGzip: return "GPX.GZ"
        case .tcxGzip: return "TCX.GZ"
        case .unsupported: return coreLocalized("Unsupported")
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
    public var compressedBytes: Int64?
    public var declaredUncompressedBytes: Int64?
    public var status: WorkoutArchiveCandidateStatus
    public var statusDetail: String?
    public var isSelectedByDefault: Bool
    /// Content hash when known during scan (often nil until import reads bytes).
    public var contentSHA256: String?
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
        compressedBytes: Int64? = nil,
        declaredUncompressedBytes: Int64? = nil,
        status: WorkoutArchiveCandidateStatus = .ready,
        statusDetail: String? = nil,
        isSelectedByDefault: Bool = false,
        contentSHA256: String? = nil,
        archiveOrder: Int = 0
    ) {
        self.id = id
        self.archiveRelativePath = archiveRelativePath
        self.providerActivityID = providerActivityID
        self.activityName = activityName
        self.activityType = activityType
        self.activityDate = activityDate
        self.format = format
        self.compressedBytes = compressedBytes
        self.declaredUncompressedBytes = declaredUncompressedBytes
        self.status = status
        self.statusDetail = statusDetail
        self.isSelectedByDefault = isSelectedByDefault
        self.contentSHA256 = contentSHA256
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

/// Diagnostics collected while scanning an archive.
public struct WorkoutArchiveScanDiagnostics: Hashable, Sendable {
    public var archiveName: String
    public var entryCount: Int
    public var ignoredEntryCount: Int
    public var unsafeEntryCount: Int
    public var metadataCSVFound: Bool
    public var metadataFilenameColumnPresent: Bool
    public var usedCaseInsensitivePathMatch: Bool
    public var ambiguousPathMatchCount: Int
    public var estimatedTotalSourceBytes: Int64
    public var warnings: [String]

    public init(
        archiveName: String = "",
        entryCount: Int = 0,
        ignoredEntryCount: Int = 0,
        unsafeEntryCount: Int = 0,
        metadataCSVFound: Bool = false,
        metadataFilenameColumnPresent: Bool = false,
        usedCaseInsensitivePathMatch: Bool = false,
        ambiguousPathMatchCount: Int = 0,
        estimatedTotalSourceBytes: Int64 = 0,
        warnings: [String] = []
    ) {
        self.archiveName = archiveName
        self.entryCount = entryCount
        self.ignoredEntryCount = ignoredEntryCount
        self.unsafeEntryCount = unsafeEntryCount
        self.metadataCSVFound = metadataCSVFound
        self.metadataFilenameColumnPresent = metadataFilenameColumnPresent
        self.usedCaseInsensitivePathMatch = usedCaseInsensitivePathMatch
        self.ambiguousPathMatchCount = ambiguousPathMatchCount
        self.estimatedTotalSourceBytes = estimatedTotalSourceBytes
        self.warnings = warnings
    }
}

/// Result of a lightweight archive scan before user selection.
public struct WorkoutArchiveScanResult: Hashable, Sendable {
    public var candidates: [WorkoutArchiveCandidate]
    public var diagnostics: WorkoutArchiveScanDiagnostics
    public var isRecognizedStravaExport: Bool
    public var rejectionMessage: String?

    public init(
        candidates: [WorkoutArchiveCandidate] = [],
        diagnostics: WorkoutArchiveScanDiagnostics = WorkoutArchiveScanDiagnostics(),
        isRecognizedStravaExport: Bool = false,
        rejectionMessage: String? = nil
    ) {
        self.candidates = candidates
        self.diagnostics = diagnostics
        self.isRecognizedStravaExport = isRecognizedStravaExport
        self.rejectionMessage = rejectionMessage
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
            case .possibleDuplicate: counts.possibleDuplicateCount += 1
            case .unsupportedActivityType: break
            case .unsupportedFormat, .missingActivityFile, .invalidMetadata, .unsafeArchiveEntry,
                 .exceedsResourceLimit, .parseFailed, .noGPSRoute, .providerConflict:
                counts.unreadableCount += 1
            }
        }
        return counts
    }
}
