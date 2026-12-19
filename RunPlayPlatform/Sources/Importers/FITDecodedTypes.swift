import FITSwiftSDK
import Foundation
import RunPlayCore

// MARK: - Decoded FIT Message Types

/// Decoded FIT file containing all parsed messages.
public struct FITDecodedFile: Sendable {
    public var fileID: FITFileIDMessage?
    public var deviceInfo: [FITDeviceInfoMessage]
    public var sessions: [FITSessionMessage]
    public var laps: [FITLapMessage]
    public var events: [FITEventMessage]
    public var records: [FITRecordMessage]
    public var activities: [FITActivityMessage]
    /// Field descriptions (global message 206) in source order.
    public var fieldDescriptions: [FITFieldDescriptionMessage]
    /// Developer data identities (global message 207) in source order.
    public var developerDataIDs: [FITDeveloperDataIDMessage]
    /// Developer field values dropped because the retention budget was
    /// exhausted before their description was known to be absent or present.
    public var droppedDeveloperFieldValueCount: Int
    /// Field description messages dropped because the description table
    /// reached its bounded capacity.
    public var droppedFieldDescriptionCount: Int
    /// All supported standard messages in their original on-disk order.
    public var orderedMessages: [FITOrderedMessage]

    public init(
        fileID: FITFileIDMessage? = nil,
        deviceInfo: [FITDeviceInfoMessage] = [],
        sessions: [FITSessionMessage] = [],
        laps: [FITLapMessage] = [],
        events: [FITEventMessage] = [],
        records: [FITRecordMessage] = [],
        activities: [FITActivityMessage] = [],
        fieldDescriptions: [FITFieldDescriptionMessage] = [],
        developerDataIDs: [FITDeveloperDataIDMessage] = [],
        droppedDeveloperFieldValueCount: Int = 0,
        droppedFieldDescriptionCount: Int = 0,
        orderedMessages: [FITOrderedMessage] = []
    ) {
        self.fileID = fileID
        self.deviceInfo = deviceInfo
        self.sessions = sessions
        self.laps = laps
        self.events = events
        self.records = records
        self.activities = activities
        self.fieldDescriptions = fieldDescriptions
        self.developerDataIDs = developerDataIDs
        self.droppedDeveloperFieldValueCount = droppedDeveloperFieldValueCount
        self.droppedFieldDescriptionCount = droppedFieldDescriptionCount
        self.orderedMessages = orderedMessages
    }
}

/// A supported standard FIT message, retained in source order for consumers
/// that need to associate records, timer events, and summary metadata.
public enum FITOrderedMessage: Sendable {
    case fileID(FITFileIDMessage)
    case record(FITRecordMessage)
    case event(FITEventMessage)
    case lap(FITLapMessage)
    case session(FITSessionMessage)
    case activity(FITActivityMessage)
    case deviceInfo(FITDeviceInfoMessage)
    case fieldDescription(FITFieldDescriptionMessage)
    case developerDataID(FITDeveloperDataIDMessage)
}

// MARK: - File ID (Global Message 0)

public struct FITFileIDMessage: Sendable {
    public var type: UInt8?         // field 0: file type enum
    public var manufacturer: UInt16? // field 1
    public var product: UInt16?      // field 2
    public var serialNumber: UInt32? // field 3
    public var timeCreated: UInt32?  // field 4: FIT timestamp
    public var number: UInt16?       // field 5

    public init() {}
}

// MARK: - Record (Global Message 20)

public struct FITRecordMessage: Sendable {
    public var timestamp: UInt32?
    public var positionLat: Int32?      // semicircles
    public var positionLong: Int32?     // semicircles
    public var altitude: UInt16?        // scaled
    public var enhancedAltitude: UInt32?
    public var distance: UInt32?        // scaled
    public var speed: UInt16?           // scaled
    public var enhancedSpeed: UInt32?
    public var heartRate: UInt8?
    public var cadence: UInt8?
    /// Native running/cycling power in watts (field 7, scale 1).
    public var power: UInt16?
    /// Native running-dynamics record fields, all `uint16` with invalid
    /// sentinel `0xFFFF`. Field numbers, scales, and units per the official
    /// Garmin FIT SDK Profile (21.214.0), identical in the C++, Swift, and
    /// Objective-C bindings:
    ///
    /// - field 39 `vertical_oscillation`: scale 10, unit mm
    ///   (C++ `src/fit_profile.cpp:1079`, Swift
    ///   `Sources/FITSwiftSDK/Profile/Mesgs/RecordMesg.swift:1158`)
    /// - field 40 `stance_time_percent`: scale 100, unit percent
    ///   (C++ `src/fit_profile.cpp:1080`, Swift `RecordMesg.swift:1159`)
    /// - field 41 `stance_time`: scale 10, unit ms
    ///   (C++ `src/fit_profile.cpp:1081`, Swift `RecordMesg.swift:1160`)
    /// - field 83 `vertical_ratio`: scale 100, unit percent
    ///   (C++ `src/fit_profile.cpp:1111`, Swift `RecordMesg.swift:1190`)
    /// - field 84 `stance_time_balance`: scale 100, unit percent
    ///   (C++ `src/fit_profile.cpp:1112`, Swift `RecordMesg.swift:1191`)
    /// - field 85 `step_length`: scale 10, unit mm
    ///   (C++ `src/fit_profile.cpp:1113`, Swift `RecordMesg.swift:1192`)
    ///
    /// Raw values are retained here; scale conversion happens in
    /// `FITDecoder`, which maps them onto the same `RoutePoint` fields the
    /// developer-field path populates.
    public var verticalOscillation: UInt16?
    public var stanceTimePercent: UInt16?
    public var stanceTime: UInt16?
    public var verticalRatio: UInt16?
    public var stanceTimeBalance: UInt16?
    public var stepLength: UInt16?
    public var temperature: Int8?
    /// Raw developer field values captured from this record. Scale, offset
    /// and the field's meaning are applied after parsing from
    /// `FITDecodedFile.fieldDescriptions`.
    public var developerFields: [FITRecordDeveloperFieldValue]

    public init() {
        developerFields = []
    }
}

// MARK: - Event (Global Message 21)

/// FIT timer event type values.
public enum FITTimerEventType: UInt8, Sendable {
    case start = 0
    case stop = 1
    case consecutiveDepreciated = 2
    case marker = 3
    case stopAll = 4
    case beginDepreciated = 5
    case endDepreciated = 6
    case endAllDepreciated = 7
    case stopDisable = 8
    case stopDisableAll = 9
}

public struct FITEventMessage: Sendable {
    public var timestamp: UInt32?
    public var event: UInt8?        // field 0: event type enum
    public var eventType: UInt8?    // field 1: event trigger type
    public var eventGroup: UInt8?   // field 2

    public init() {}

    /// Returns the timer event type if this is a timer event (event == 0).
    public var timerEventType: FITTimerEventType? {
        guard event == 0 else { return nil }
        return eventType.flatMap(FITTimerEventType.init)
    }
}

// MARK: - Lap (Global Message 19)

public struct FITLapMessage: Sendable {
    public var messageIndex: UInt16?
    public var timestamp: UInt32?
    public var startTime: UInt32?
    public var startPositionLat: Int32?
    public var startPositionLong: Int32?
    public var endPositionLat: Int32?
    public var endPositionLong: Int32?
    public var totalElapsedTime: UInt32?    // scaled 1000
    public var totalTimerTime: UInt32?      // scaled 1000
    public var totalDistance: UInt32?       // scaled 100
    public var totalCalories: UInt16?
    public var totalAscent: UInt16?
    public var totalDescent: UInt16?
    public var averageSpeed: UInt16?        // scaled 1000
    public var maximumSpeed: UInt16?        // scaled 1000
    /// FIT Profile enhanced_avg_speed (field 110), scaled 1000.
    public var enhancedAverageSpeed: UInt32?
    /// FIT Profile enhanced_max_speed (field 111), scaled 1000.
    public var enhancedMaximumSpeed: UInt32?
    public var averageHeartRate: UInt8?
    public var maximumHeartRate: UInt8?
    public var averageCadence: UInt8?
    public var event: UInt8?
    public var eventType: UInt8?
    public var eventGroup: UInt8?
    public var lapTrigger: UInt8?
    public var sport: UInt8?

    public init() {}
}

// MARK: - Session (Global Message 18)

public struct FITSessionMessage: Sendable {
    public var timestamp: UInt32?
    public var startTime: UInt32?
    public var startPositionLat: Int32?
    public var startPositionLong: Int32?
    public var sport: UInt8?            // field 5
    public var subSport: UInt8?         // field 6
    public var totalElapsedTime: UInt32?    // scaled 1000, field 7
    public var totalTimerTime: UInt32?      // scaled 1000, field 8
    public var totalDistance: UInt32?       // scaled 100, field 9
    public var totalAscent: UInt16?
    public var totalDescent: UInt16?
    public var averageSpeed: UInt16?        // scaled 1000
    public var maximumSpeed: UInt16?        // scaled 1000
    public var averageHeartRate: UInt8?
    public var maximumHeartRate: UInt8?
    public var averageCadence: UInt8?
    public var event: UInt8?
    public var eventType: UInt8?
    /// Index of the first lap message belonging to this session.
    public var firstLapIndex: UInt16?
    /// Number of lap messages belonging to this session.
    public var numberOfLaps: UInt16?
    public var eventGroup: UInt8?
    public var trigger: UInt8?
    public var necLong: Int32?          // field 29
    public var necLat: Int32?           // field 30
    public var swcLong: Int32?          // field 31
    public var swcLat: Int32?           // field 32

    public init() {}
}

// MARK: - Activity (Global Message 34)

public struct FITActivityMessage: Sendable {
    public var timestamp: UInt32?
    public var totalTimerTime: UInt32?  // scaled 1000
    public var localTimestamp: UInt32?
    public var numSessions: UInt16?
    public var type: UInt8?             // activity type
    public var event: UInt8?
    public var eventType: UInt8?
    public var eventGroup: UInt8?

    public init() {}
}

// MARK: - Device Info (Global Message 23)

public struct FITDeviceInfoMessage: Sendable {
    public var timestamp: UInt32?
    public var serialNumber: UInt32?
    public var manufacturer: UInt16?
    public var product: UInt16?
    public var softwareVersion: UInt16?     // scaled 100
    public var hardwareVersion: UInt8?
    public var deviceIndex: UInt8?
    /// Raw `device_type`. Its meaning depends on `sourceType`: when the source
    /// is local (5) it is the `local_device_type` subfield (4 = barometer).
    public var deviceType: UInt8?
    /// Raw `source_type` (field 25): how the device is connected; 5 = local.
    public var sourceType: UInt8?
    public var productName: String?

    public init() {}
}

// MARK: - FIT Profile Constants

/// FIT base type encoding values from the protocol spec.
public enum FITBaseType: UInt8, Sendable {
    case `enum` = 0
    case sint8 = 1
    case uint8 = 2
    case sint16 = 0x83
    case uint16 = 0x84
    case sint32 = 0x85
    case uint32 = 0x86
    case string = 0x07
    case float32 = 0x88
    case float64 = 0x89
    case uint8z = 0x0A
    case uint16z = 0x8B
    case uint32z = 0x8C
    case byte = 0x0D
    case sint64 = 0x8E
    case uint64 = 0x8F
    case uint64z = 0x90
}

// MARK: - FIT Sport Values

/// The FIT profile `sport` enum, as Garmin's FIT SDK defines it.
public typealias FITSport = Sport

extension Sport {
    /// Whether the product imports this sport as a run: `running` and
    /// `wheelchair_push_run`. `wheelchair_push_walk` is unsupported, as
    /// walking is.
    public var isRunning: Bool {
        self == .running || self == .wheelchairPushRun
    }
}
