import Foundation
import Synchronization
import TabularData

/// Errors from reading the Strava activities CSV.
enum WorkoutArchiveCSVError: Error, LocalizedError, Equatable, Sendable {
    case oversizedField
    case oversizedRow
    case tooManyRows
    case malformed
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .oversizedField: return coreLocalized("CSV field exceeds size limit")
        case .oversizedRow: return coreLocalized("CSV row exceeds size limit")
        case .tooManyRows: return coreLocalized("CSV has too many rows")
        case .malformed: return coreLocalized("CSV is malformed")
        case .cancelled: return coreLocalized("CSV parsing was cancelled")
        }
    }
}

/// One metadata row from a Strava activities CSV (column-order independent).
public struct StravaActivityMetadataRow: Hashable, Sendable {
    public var activityID: String?
    public var activityName: String?
    public var activityType: String?
    public var activityDate: Date?
    public var filename: String?
    public var distanceMeters: Double?
    public var elapsedTimeSeconds: Double?
    public var movingTimeSeconds: Double?
    /// Original row index in the CSV body (0-based).
    public var rowIndex: Int

    public init(
        activityID: String? = nil,
        activityName: String? = nil,
        activityType: String? = nil,
        activityDate: Date? = nil,
        filename: String? = nil,
        distanceMeters: Double? = nil,
        elapsedTimeSeconds: Double? = nil,
        movingTimeSeconds: Double? = nil,
        rowIndex: Int = 0
    ) {
        self.activityID = activityID
        self.activityName = activityName
        self.activityType = activityType
        self.activityDate = activityDate
        self.filename = filename
        self.distanceMeters = distanceMeters
        self.elapsedTimeSeconds = elapsedTimeSeconds
        self.movingTimeSeconds = movingTimeSeconds
        self.rowIndex = rowIndex
    }
}

/// Result of parsing a Strava activities metadata CSV.
public struct StravaActivityMetadataTable: Hashable, Sendable {
    public var rows: [StravaActivityMetadataRow]
    public var hasFilenameColumn: Bool
    public var recognizedHeaders: [String]
    public var unknownHeaders: [String]

    public init(
        rows: [StravaActivityMetadataRow] = [],
        hasFilenameColumn: Bool = false,
        recognizedHeaders: [String] = [],
        unknownHeaders: [String] = []
    ) {
        self.rows = rows
        self.hasFilenameColumn = hasFilenameColumn
        self.recognizedHeaders = recognizedHeaders
        self.unknownHeaders = unknownHeaders
    }
}

/// Strava activities.csv reader on TabularData, with resource limits and
/// cancellation.
public struct WorkoutArchiveCSVParser: Sendable {

    public let policy: WorkoutArchiveSecurityPolicy

    public init(policy: WorkoutArchiveSecurityPolicy = .default) {
        self.policy = policy
    }

    /// Every cell is read as text: empty cells are nil, and no Boolean,
    /// number or date inference runs.
    /// `CSVReadingOptions` is not `Sendable`, so each read builds its own.
    private static var readingOptions: CSVReadingOptions {
        CSVReadingOptions(
            hasHeaderRow: true,
            nilEncodings: [""],
            trueEncodings: [],
            falseEncodings: [],
            floatingPointType: .double,
            ignoresEmptyLines: true,
            usesQuoting: true,
            usesEscaping: false,
            delimiter: ","
        )
    }

    /// Parse raw CSV bytes (RFC 4180, optional UTF-8 BOM) into a string-typed
    /// frame. TabularData renames a repeated header by appending `.1`, `.2`.
    ///
    /// TabularData reads the whole buffer in one call, so cancellation is
    /// checked before it and then per row; the buffer is already bounded by
    /// `maxMetadataCSVBytes`. Field, row and row-count limits are checked on
    /// the parsed header names and cells.
    func parseFrame(
        from data: Data,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> DataFrame {
        if data.count > policy.maxMetadataCSVBytes {
            throw WorkoutArchiveCSVError.oversizedRow
        }
        if isCancelled() { throw WorkoutArchiveCSVError.cancelled }

        let frame: DataFrame
        do {
            // A header-only read names the columns, so the full read can type
            // each one as a string.
            let header = try DataFrame(csvData: data, rows: 0..<0, options: Self.readingOptions)
            let types = Dictionary(
                header.columns.map { ($0.name, CSVType.string) },
                uniquingKeysWith: { first, _ in first }
            )
            frame = try DataFrame(csvData: data, types: types, options: Self.readingOptions)
        } catch is CSVReadingError {
            throw WorkoutArchiveCSVError.malformed
        }

        // The header counts as a row, as it is one in the file.
        if frame.rows.count + 1 > policy.maxCSVRows {
            throw WorkoutArchiveCSVError.tooManyRows
        }
        // The header's names are fields of a row too. A repeated name is
        // measured with the suffix TabularData gave it.
        try checkLimits(of: frame.columns.map(\.name))
        for (offset, row) in frame.rows.enumerated() {
            if offset % policy.cancellationCheckStride == 0, isCancelled() {
                throw WorkoutArchiveCSVError.cancelled
            }
            try checkLimits(of: row.map { $0 as? String })
        }
        return frame
    }

    private func checkLimits(of fields: [String?]) throws {
        // Separators count toward the row, as they do in the file.
        var rowBytes = max(0, fields.count - 1)
        for case let field? in fields {
            let fieldBytes = field.utf8.count
            if fieldBytes > policy.maxCSVFieldBytes {
                throw WorkoutArchiveCSVError.oversizedField
            }
            rowBytes += fieldBytes
        }
        if rowBytes > policy.maxCSVRowBytes {
            throw WorkoutArchiveCSVError.oversizedRow
        }
    }

    /// Parse a Strava activities.csv into structured metadata rows.
    public func parseStravaActivitiesCSV(
        from data: Data,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> StravaActivityMetadataTable {
        let frame = try parseFrame(from: data, isCancelled: isCancelled)
        let headerRow = frame.columns.map(\.name)
        let headers = headerRow.map { Self.normalizeHeader($0) }
        var columnMap: [StravaCSVColumn: Int] = [:]
        var recognized: [String] = []
        var unknown: [String] = []

        for (index, header) in headers.enumerated() {
            if let column = StravaCSVColumn.match(header) {
                // First match wins for aliases.
                if columnMap[column] == nil {
                    columnMap[column] = index
                    recognized.append(headerRow[index])
                }
            } else if !header.isEmpty {
                unknown.append(headerRow[index])
            }
        }

        var body: [StravaActivityMetadataRow] = []
        body.reserveCapacity(frame.rows.count)

        for (offset, row) in frame.rows.enumerated() {
            if offset % policy.cancellationCheckStride == 0, isCancelled() {
                throw WorkoutArchiveCSVError.cancelled
            }
            func field(_ column: StravaCSVColumn) -> String? {
                guard let idx = columnMap[column], let cell = row[idx] as? String else { return nil }
                let value = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }

            let id = field(.activityID)
            let name = field(.activityName)
            let type = field(.activityType) ?? field(.sportType)
            let date = Self.parseDate(field(.activityDate))
            let filename = field(.filename)
            let distance = Self.parseDouble(field(.distance))
            let elapsed = Self.parseDouble(field(.elapsedTime))
            let moving = Self.parseDouble(field(.movingTime))

            // A row with only distance or time names no activity.
            if id == nil, name == nil, type == nil, filename == nil, date == nil {
                continue
            }

            body.append(StravaActivityMetadataRow(
                activityID: id,
                activityName: name,
                activityType: type,
                activityDate: date,
                filename: filename,
                distanceMeters: distance,
                elapsedTimeSeconds: elapsed,
                movingTimeSeconds: moving,
                rowIndex: offset
            ))
        }

        return StravaActivityMetadataTable(
            rows: body,
            hasFilenameColumn: columnMap[.filename] != nil,
            recognizedHeaders: recognized,
            unknownHeaders: unknown
        )
    }

    // MARK: - Header / value helpers

    public static func normalizeHeader(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }

    // `ISO8601DateFormatter` is not `Sendable`, so each shared instance sits
    // behind a mutex.
    private static let isoFractionalFormatter = Mutex({
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }())

    private static let isoBasicFormatter = Mutex({
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }())

    private static let dateFormats = [
        "MMM d, yyyy, h:mm:ss a",
        "MMM dd, yyyy, h:mm:ss a",
        "yyyy-MM-dd'T'HH:mm:ssZ",
        "yyyy-MM-dd'T'HH:mm:ss'Z'",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd",
        "M/d/yyyy H:mm:ss",
        "M/d/yyyy h:mm:ss a",
    ]

    private static let fallbackFormatters: [DateFormatter] = {
        dateFormats.map { format in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = format
            return f
        }
    }()

    public static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }

        if let d = isoFractionalFormatter.withLock({ $0.date(from: raw) }) { return d }
        if let d = isoBasicFormatter.withLock({ $0.date(from: raw) }) { return d }

        for f in fallbackFormatters {
            if let d = f.date(from: raw) { return d }
        }
        return nil
    }

    public static func parseDouble(_ raw: String?) -> Double? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned = raw.replacingOccurrences(of: ",", with: "")
        return Double(cleaned)
    }
}

/// Known Strava activities.csv columns (aliases normalized).
enum StravaCSVColumn: Hashable, CaseIterable {
    case activityID
    case activityName
    case activityType
    case sportType
    case activityDate
    case filename
    case distance
    case elapsedTime
    case movingTime

    static func match(_ normalizedHeader: String) -> StravaCSVColumn? {
        switch normalizedHeader {
        case "activity id", "activityid", "id":
            return .activityID
        case "activity name", "activityname", "name", "title":
            return .activityName
        case "activity type", "activitytype", "type":
            return .activityType
        case "sport type", "sporttype", "sport":
            return .sportType
        case "activity date", "activitydate", "date", "start date", "start date local":
            return .activityDate
        case "filename", "file name", "file", "activity file", "activity filename":
            return .filename
        case "distance", "distance meters", "distance (m)":
            return .distance
        case "elapsed time", "elapsedtime", "elapsed time (s)", "timer time":
            return .elapsedTime
        case "moving time", "movingtime", "moving time (s)":
            return .movingTime
        default:
            return nil
        }
    }
}
