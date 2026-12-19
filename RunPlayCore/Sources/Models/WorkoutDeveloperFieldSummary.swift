import Foundation

/// Persisted record of which developer (FIT) fields a workout carries:
/// per-application provenance, per-field metadata and statistics, and the
/// diagnostics that explain what was recognised, retained, or skipped.
///
/// Unrecognised fields are retained as metadata plus min/max/mean statistics
/// — enough to answer "what is my watch recording that RunPlay Studio does
/// not understand?" — without persisting per-point value series. The source
/// file remains the record; reimporting it is the path to anything richer.
public struct WorkoutDeveloperFieldSummary: Codable, Sendable, Hashable {
    /// Identity of one developer data application (developer_data_id).
    public struct Source: Codable, Sendable, Hashable {
        public let developerDataIndex: Int
        public let developerIDHex: String?
        public let applicationIDHex: String?
        public let manufacturerID: Int?
        public let applicationVersion: Int?

        public init(
            developerDataIndex: Int, developerIDHex: String?, applicationIDHex: String?,
            manufacturerID: Int?, applicationVersion: Int?
        ) {
            self.developerDataIndex = developerDataIndex
            self.developerIDHex = developerIDHex
            self.applicationIDHex = applicationIDHex
            self.manufacturerID = manufacturerID
            self.applicationVersion = applicationVersion
        }
    }

    public enum FieldStatus: String, Codable, Sendable, Hashable {
        /// Mapped onto route-point fields (power, dynamics).
        case mapped
        /// Recognised name with no per-point home; retained as statistics.
        case recognizedRetained
        /// Unknown field retained as metadata and statistics.
        case retained
    }

    /// One developer field's metadata and aggregate statistics.
    public struct Field: Codable, Sendable, Hashable {
        public let fieldName: String
        public let unit: String?
        public let baseType: String?
        public let scale: Double?
        public let offset: Double?
        public let developerDataIndex: Int
        /// Canonical metric key (for example "powerWatts") when recognised.
        public let mappedMetric: String?
        public let status: FieldStatus
        public let sampleCount: Int
        /// Share of the workout's route points carrying a valid value.
        public let coverage: Double
        public let minimum: Double?
        public let maximum: Double?
        public let mean: Double?

        public init(
            fieldName: String, unit: String?, baseType: String?, scale: Double?, offset: Double?,
            developerDataIndex: Int, mappedMetric: String?, status: FieldStatus, sampleCount: Int,
            coverage: Double, minimum: Double?, maximum: Double?, mean: Double?
        ) {
            self.fieldName = fieldName
            self.unit = unit
            self.baseType = baseType
            self.scale = scale
            self.offset = offset
            self.developerDataIndex = developerDataIndex
            self.mappedMetric = mappedMetric
            self.status = status
            self.sampleCount = sampleCount
            self.coverage = coverage
            self.minimum = minimum
            self.maximum = maximum
            self.mean = mean
        }
    }

    public let sources: [Source]
    public let fields: [Field]
    /// Developer data index that supplied power, when a developer field did.
    public let powerSourceDeveloperDataIndex: Int?
    /// True when power came only from the native record field.
    public let powerSourceIsNativeRecordField: Bool
    /// True when running dynamics came only from the native record fields
    /// (39/41/83/84/85). False when a developer field supplied any dynamics
    /// value, and false when the workout carries no dynamics at all.
    public let dynamicsSourceIsNativeRecordField: Bool
    /// Human-readable diagnostics: skipped values, dropped descriptions,
    /// truncation, accumulation declarations, source conflicts.
    public let notes: [String]

    /// Bounded number of per-field records persisted; fields beyond the cap
    /// are counted in `notes` rather than retained.
    public static let maximumRetainedFieldCount = 16

    /// Bounded number of field names spelled out in the non-zero-offset
    /// note; the rest are summarised as a count so one odd file cannot
    /// produce an unbounded diagnostic string.
    package static let maximumNamedOffsetFields = 4

    public init(
        sources: [Source],
        fields: [Field],
        powerSourceDeveloperDataIndex: Int?,
        powerSourceIsNativeRecordField: Bool,
        dynamicsSourceIsNativeRecordField: Bool,
        notes: [String]
    ) {
        self.sources = sources
        self.fields = fields
        self.powerSourceDeveloperDataIndex = powerSourceDeveloperDataIndex
        self.powerSourceIsNativeRecordField = powerSourceIsNativeRecordField
        self.dynamicsSourceIsNativeRecordField = dynamicsSourceIsNativeRecordField
        self.notes = notes
    }
}
