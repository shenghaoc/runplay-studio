import Foundation

// MARK: - Status

/// Structured reason a discovered FIT session is or is not importable.
///
/// Free-form strings are never the only representation: `statusDetail` adds
/// context, but selection, reporting, and tests key off this enum.
public enum FITSessionCandidateStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case ready
    case duplicate
    case unsupportedSport
    case noGPSRoute
    case invalidBoundaries
    case ambiguousAttribution
    case exceedsResourceLimit
    case parseFailed

    /// Only `.ready` is ever selected by default.
    public var isImportableByDefault: Bool {
        self == .ready
    }

    public var userFacingSummary: String {
        switch self {
        case .ready: return coreLocalized("Ready")
        case .duplicate: return coreLocalized("Already imported")
        case .unsupportedSport: return coreLocalized("Unsupported sport")
        case .noGPSRoute: return coreLocalized("No GPS route")
        case .invalidBoundaries: return coreLocalized("Missing session boundaries")
        case .ambiguousAttribution: return coreLocalized("Ambiguous session data")
        case .exceedsResourceLimit: return coreLocalized("Exceeds resource limit")
        case .parseFailed: return coreLocalized("Could not parse")
        }
    }
}

// MARK: - Descriptor

/// One session discovered inside a FIT container.
///
/// Deliberately lightweight: it never retains records, route points, decoded
/// message containers, or UI types, so the review sheet can stay open without
/// pinning a parsed FIT file in memory.
public struct FITSessionDescriptor: Identifiable, Hashable, Sendable {
    /// Stable identity, equal to `providerActivityID`.
    public var id: String { providerActivityID }

    /// Zero-based ordinal in FIT source order. Display order follows this.
    public let sourceIndex: Int
    public let startDate: Date?
    public let endDate: Date?
    public let sport: FITSessionSportClassification
    /// Human-readable sport name, e.g. "Running".
    public let sportDescription: String
    public let subSportDescription: String?
    public let elapsedSeconds: Double?
    public let timerSeconds: Double?
    public let reportedDistanceMeters: Double?
    /// Records attributed to this session that carry usable GPS coordinates.
    public let gpsRecordCount: Int
    public let recordedLapCount: Int
    public let status: FITSessionCandidateStatus
    public let statusDetail: String?
    public let isSelectedByDefault: Bool
    /// Versioned content-derived identity — never a bare array index.
    public let providerActivityID: String
    /// Concise, user-facing name. Contains no fingerprints or FIT internals.
    public let displayName: String

    public init(
        sourceIndex: Int,
        startDate: Date? = nil,
        endDate: Date? = nil,
        sport: FITSessionSportClassification,
        sportDescription: String,
        subSportDescription: String? = nil,
        elapsedSeconds: Double? = nil,
        timerSeconds: Double? = nil,
        reportedDistanceMeters: Double? = nil,
        gpsRecordCount: Int = 0,
        recordedLapCount: Int = 0,
        status: FITSessionCandidateStatus,
        statusDetail: String? = nil,
        isSelectedByDefault: Bool = false,
        providerActivityID: String,
        displayName: String
    ) {
        self.sourceIndex = sourceIndex
        self.startDate = startDate
        self.endDate = endDate
        self.sport = sport
        self.sportDescription = sportDescription
        self.subSportDescription = subSportDescription
        self.elapsedSeconds = elapsedSeconds
        self.timerSeconds = timerSeconds
        self.reportedDistanceMeters = reportedDistanceMeters
        self.gpsRecordCount = gpsRecordCount
        self.recordedLapCount = recordedLapCount
        self.status = status
        self.statusDetail = statusDetail
        self.isSelectedByDefault = isSelectedByDefault
        self.providerActivityID = providerActivityID
        self.displayName = displayName
    }

    /// One-based ordinal for user-facing text.
    public var displayOrdinal: Int { sourceIndex + 1 }
}

// MARK: - Scan result

/// Where a scanned FIT container should be routed.
public enum FITSessionScanRouting: String, Codable, Hashable, Sendable {
    /// Zero or one session message: use the single-workout path.
    case direct
    /// Two or more session messages: present the review sheet.
    case review
}

/// Result of scanning a FIT container before user selection.
public struct FITSessionScanResult: Hashable, Sendable {
    public var routing: FITSessionScanRouting
    public var fileName: String
    /// Lowercase hex SHA-256 of the whole original container.
    public var containerSHA256: String
    /// Session messages present in the container.
    public var totalSessionMessageCount: Int
    /// Descriptors in FIT source order.
    public var candidates: [FITSessionDescriptor]
    public var warnings: [String]

    public init(
        routing: FITSessionScanRouting = .direct,
        fileName: String = "",
        containerSHA256: String = "",
        totalSessionMessageCount: Int = 0,
        candidates: [FITSessionDescriptor] = [],
        warnings: [String] = []
    ) {
        self.routing = routing
        self.fileName = fileName
        self.containerSHA256 = containerSHA256
        self.totalSessionMessageCount = totalSessionMessageCount
        self.candidates = candidates
        self.warnings = warnings
    }

    /// The sessions an import adds, in FIT source order.
    public var newRuns: [FITSessionDescriptor] {
        candidates.filter { $0.status == .ready }.sorted { $0.sourceIndex < $1.sourceIndex }
    }

    public var counts: WorkoutBatchScanCounts {
        var counts = WorkoutBatchScanCounts()
        for candidate in candidates {
            switch candidate.status {
            case .ready: counts.newCount += 1
            case .duplicate: counts.alreadyImportedCount += 1
            case .unsupportedSport: break
            case .noGPSRoute, .invalidBoundaries, .ambiguousAttribution, .exceedsResourceLimit, .parseFailed:
                counts.unreadableCount += 1
            }
        }
        return counts
    }
}

// MARK: - Errors

/// Errors raised while opening or scanning a FIT container for sessions.
public enum FITSessionImportError: Error, LocalizedError, Equatable, Sendable {
    case notLocalFile
    case containerTooLarge
    case cannotReadFile(String)
    case tooManySessions(Int)

    public var errorDescription: String? {
        switch self {
        case .notLocalFile:
            return coreLocalized("Only local files can be imported.")
        case .containerTooLarge:
            return coreLocalized("This FIT file exceeds the maximum supported size.")
        case .cannotReadFile(let detail):
            return coreLocalized("Could not read the FIT file. \(detail)")
        case .tooManySessions(let limit):
            return coreLocalized("This FIT file contains more than \(limit) sessions, which is more than RunPlay Studio can review safely.")
        }
    }
}
