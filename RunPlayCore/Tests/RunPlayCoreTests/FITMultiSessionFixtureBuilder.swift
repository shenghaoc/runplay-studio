import FITSwiftSDK
import Foundation
@testable import RunPlayCore

/// Builds synthetic multi-session FIT binaries for tests with the Garmin FIT
/// SDK Encoder. The encoded containers carry the SDK's real file header and
/// CRCs; this target never hand-assembles valid FIT bytes.
///
/// Entirely synthetic: no real workout data, coordinates, or device identifiers
/// are committed to the repository.
enum FITMultiSessionFixtureBuilder {

    static let baseTimestamp: UInt32 = 1_000_000_000

    /// Raw payload for one record developer field.
    enum DeveloperRawValue {
        case uint8(UInt8)
        case uint16(UInt16)
        case sint16(Int16)
        case uint32(UInt32)
        case float32(Float32)
        case float64(Float64)

        var baseType: FITBaseType {
            switch self {
            case .uint8: .uint8
            case .uint16: .uint16
            case .sint16: .sint16
            case .uint32: .uint32
            case .float32: .float32
            case .float64: .float64
            }
        }

        var rawValue: Any {
            switch self {
            case .uint8(let value): value
            case .uint16(let value): value
            case .sint16(let value): value
            case .uint32(let value): value
            case .float32(let value): value
            case .float64(let value): value
            }
        }
    }

    /// One developer field value written into a record message.
    struct DeveloperValueSpec {
        var developerDataIndex: UInt8
        var fieldNumber: UInt8
        var baseType: FITBaseType
        var value: DeveloperRawValue
    }

    /// One `field_description` message (global 206).
    struct FieldDescriptionSpec {
        var developerDataIndex: UInt8
        var fieldDefinitionNumber: UInt8
        var baseType: FITBaseType
        var fieldName: String
        var units: String? = nil
        var scale: UInt8? = nil
        var offset: Int8? = nil
        var accumulate: String? = nil
    }

    /// One `developer_data_id` message (global 207).
    struct DeveloperDataIDSpec {
        var developerDataIndex: UInt8
        var applicationID: Data? = nil
        var developerID: Data? = nil
        var manufacturerID: UInt16? = nil
        var applicationVersion: UInt32? = nil
    }

    struct RecordSpec {
        var offsetSeconds: UInt32
        var hasValidTimestamp: Bool = true
        var hasValidCoordinates: Bool = true
        /// Semicircle offset applied to the fixture's base coordinate.
        var coordinateStep: Int32 = 0
        var distanceMeters: Double = 0
        /// Developer field payloads; the definition is the union across specs.
        var developerFields: [DeveloperValueSpec] = []
        /// Native record power field 7 (watts). Only written when the build
        /// enables the native power field.
        var nativePowerWatts: UInt16? = nil
        /// Native running-dynamics record fields (raw uint16 values). Only
        /// written when the build enables the native dynamics fields;
        /// omitted fields encode the 0xFFFF invalid sentinel.
        var nativeDynamics: NativeDynamicsSpec? = nil
    }

    /// Raw native running-dynamics record values. Field numbers, scales,
    /// and units per the official Garmin FIT SDK Profile 21.214.0: 39
    /// vertical oscillation scale 10 mm, 40 stance time percent scale 100
    /// percent, 41 stance time scale 10 ms, 83 vertical ratio scale 100
    /// percent, 84 stance time balance scale 100 percent, 85 step length
    /// scale 10 mm.
    struct NativeDynamicsSpec {
        var verticalOscillation: UInt16? = nil
        var stanceTimePercent: UInt16? = nil
        var stanceTime: UInt16? = nil
        var verticalRatio: UInt16? = nil
        var stanceTimeBalance: UInt16? = nil
        var stepLength: UInt16? = nil
    }

    struct EventSpec {
        var offsetSeconds: UInt32
        var timerEventType: UInt8
        var hasValidTimestamp: Bool = true
    }

    struct LapSpec {
        var messageIndex: UInt16?
        var startOffsetSeconds: UInt32?
        var endOffsetSeconds: UInt32?
        var elapsedSeconds: UInt32 = 60
        var distanceMeters: UInt32 = 1_000
        var trigger: UInt8 = 0
    }

    struct SessionSpec {
        var startOffsetSeconds: UInt32?
        var endOffsetSeconds: UInt32?
        var sport: FITSport? = .running
        var subSport: UInt8 = 0
        var elapsedSeconds: UInt32 = 100
        /// Raw `total_elapsed_time` in milliseconds, bypassing `elapsedSeconds`.
        /// Use `0xFFFF_FFFF` to encode the FIT invalid-value sentinel.
        var elapsedMillisecondsOverride: UInt32?
        var timerSeconds: UInt32 = 100
        var distanceMeters: UInt32 = 1_000
        var firstLapIndex: UInt16 = 0xFFFF
        var numberOfLaps: UInt16 = 0xFFFF
    }

    /// One `device_info` message. `deviceType` means `local_device_type` only
    /// when `sourceType` is local (5); nil writes the FIT invalid value.
    struct DeviceInfoSpec {
        var deviceIndex: UInt8 = 0
        var deviceType: UInt8?
        var sourceType: UInt8?
    }

    /// Assemble a FIT container from explicit message specifications using the
    /// official SDK Encoder.
    ///
    /// Messages are written device infos → developer ids → field descriptions →
    /// records → events → laps → sessions, which is the usual device layout
    /// (summary messages trail their samples). Set `descriptionsFollowRecords` to
    /// build the out-of-order case where descriptions trail their users.
    /// `redescribed` writes more descriptions after the records, then a new
    /// record definition and its records: a field described again.
    static func build(
        records: [RecordSpec],
        events: [EventSpec] = [],
        laps: [LapSpec] = [],
        sessions: [SessionSpec],
        developerDataIDs: [DeveloperDataIDSpec] = [],
        fieldDescriptions: [FieldDescriptionSpec] = [],
        descriptionsFollowRecords: Bool = false,
        redescribed: (fieldDescriptions: [FieldDescriptionSpec], records: [RecordSpec])? = nil,
        includeNativePowerField: Bool = false,
        includeNativeDynamicsFields: Bool = false,
        deviceInfos: [DeviceInfoSpec] = []
    ) -> Data {
        let encoder = Encoder()

        for deviceInfo in deviceInfos {
            encoder.write(mesg: deviceInfoMessage(deviceInfo))
        }

        // A field description needs its developer_data_id first (FIT
        // protocol; Garmin's SDK drops the description otherwise), so a spec
        // that names none gets a bare identity per developer data index.
        let identities = resolvedIdentities(
            developerDataIDs: developerDataIDs,
            fieldDescriptions: fieldDescriptions,
            redescribed: redescribed
        )
        let identityMessages = identities.map { developerDataIDMessage($0) }
        for message in identityMessages {
            encoder.write(mesg: message)
        }

        let descriptionMessages = fieldDescriptions.map { fieldDescriptionMessage($0) }
        if !descriptionsFollowRecords {
            for message in descriptionMessages {
                encoder.write(mesg: message)
            }
        }

        writeRecords(
            records,
            descriptionSpecs: fieldDescriptions,
            descriptionMessages: descriptionMessages,
            identities: identityMessages,
            encoder: encoder,
            includePower: includeNativePowerField,
            includeDynamics: includeNativeDynamicsFields
        )

        if descriptionsFollowRecords {
            for message in descriptionMessages {
                encoder.write(mesg: message)
            }
        }

        if let redescribed {
            let secondMessages = redescribed.fieldDescriptions.map { fieldDescriptionMessage($0) }
            for message in secondMessages {
                encoder.write(mesg: message)
            }
            writeRecords(
                redescribed.records,
                descriptionSpecs: redescribed.fieldDescriptions,
                descriptionMessages: secondMessages,
                identities: identityMessages,
                encoder: encoder,
                includePower: includeNativePowerField,
                includeDynamics: includeNativeDynamicsFields
            )
        }

        for event in events {
            encoder.write(mesg: eventMessage(event))
        }
        for lap in laps {
            encoder.write(mesg: lapMessage(lap))
        }
        for session in sessions {
            encoder.write(mesg: sessionMessage(session))
        }

        return encoder.close()
    }

    private static func resolvedIdentities(
        developerDataIDs: [DeveloperDataIDSpec],
        fieldDescriptions: [FieldDescriptionSpec],
        redescribed: (fieldDescriptions: [FieldDescriptionSpec], records: [RecordSpec])?
    ) -> [DeveloperDataIDSpec] {
        guard developerDataIDs.isEmpty else { return developerDataIDs }
        var indexes = Set(fieldDescriptions.map(\.developerDataIndex))
        if let redescribed {
            indexes.formUnion(redescribed.fieldDescriptions.map(\.developerDataIndex))
        }
        return indexes.sorted().map { DeveloperDataIDSpec(developerDataIndex: $0) }
    }

    private static func writeRecords(
        _ records: [RecordSpec],
        descriptionSpecs: [FieldDescriptionSpec],
        descriptionMessages: [FieldDescriptionMesg],
        identities: [DeveloperDataIdMesg],
        encoder: Encoder,
        includePower: Bool,
        includeDynamics: Bool
    ) {
        let lookup = descriptionLookup(specs: descriptionSpecs, messages: descriptionMessages)
        let definitions = recordDeveloperDefinitions(from: records)
        for record in records {
            encoder.write(mesg: recordMessage(
                record,
                developerDefinitions: definitions,
                descriptionLookup: lookup,
                identities: identities,
                includePower: includePower,
                includeDynamics: includeDynamics
            ))
        }
    }

    // MARK: - Convenience fixtures

    /// Two sequential, non-overlapping running sessions with distinct routes.
    static func twoSequentialRuns(
        firstRecordCount: Int = 10,
        secondRecordCount: Int = 10,
        gapSeconds: UInt32 = 600
    ) -> Data {
        var records: [RecordSpec] = []
        for index in 0..<firstRecordCount {
            records.append(RecordSpec(
                offsetSeconds: UInt32(index * 10),
                coordinateStep: Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }
        let secondStart = UInt32(max(0, firstRecordCount - 1) * 10) + gapSeconds
        for index in 0..<secondRecordCount {
            records.append(RecordSpec(
                offsetSeconds: secondStart + UInt32(index * 10),
                coordinateStep: 500_000 + Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }

        let firstEnd = UInt32(max(0, firstRecordCount - 1) * 10)
        let secondEnd = secondStart + UInt32(max(0, secondRecordCount - 1) * 10)
        return build(
            records: records,
            sessions: [
                SessionSpec(
                    startOffsetSeconds: 0,
                    endOffsetSeconds: firstEnd,
                    elapsedSeconds: firstEnd,
                    timerSeconds: firstEnd
                ),
                SessionSpec(
                    startOffsetSeconds: secondStart,
                    endOffsetSeconds: secondEnd,
                    elapsedSeconds: secondEnd - secondStart,
                    timerSeconds: secondEnd - secondStart
                )
            ]
        )
    }

    /// One running session followed by a session of another sport.
    static func runningPlus(sport: FITSport) -> Data {
        var records: [RecordSpec] = []
        for index in 0..<10 {
            records.append(RecordSpec(
                offsetSeconds: UInt32(index * 10),
                coordinateStep: Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }
        for index in 0..<10 {
            records.append(RecordSpec(
                offsetSeconds: 1_000 + UInt32(index * 10),
                coordinateStep: 500_000 + Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }
        return build(
            records: records,
            sessions: [
                SessionSpec(
                    startOffsetSeconds: 0,
                    endOffsetSeconds: 90,
                    elapsedSeconds: 90,
                    timerSeconds: 90
                ),
                SessionSpec(
                    startOffsetSeconds: 1_000,
                    endOffsetSeconds: 1_090,
                    sport: sport,
                    elapsedSeconds: 90,
                    timerSeconds: 90
                )
            ]
        )
    }

    /// One ordinary single-session running file.
    static func singleRunningSession(recordCount: Int = 12) -> Data {
        var records: [RecordSpec] = []
        for index in 0..<recordCount {
            records.append(RecordSpec(
                offsetSeconds: UInt32(index * 10),
                coordinateStep: Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }
        let end = UInt32(max(0, recordCount - 1) * 10)
        return build(
            records: records,
            sessions: [
                SessionSpec(
                    startOffsetSeconds: 0,
                    endOffsetSeconds: end,
                    elapsedSeconds: end,
                    timerSeconds: end
                )
            ]
        )
    }

    /// A legacy container: GPS records but no session message at all.
    static func legacyNoSessions(recordCount: Int = 12) -> Data {
        var records: [RecordSpec] = []
        for index in 0..<recordCount {
            records.append(RecordSpec(
                offsetSeconds: UInt32(index * 10),
                coordinateStep: Int32(index) * 2_000,
                distanceMeters: Double(index) * 100
            ))
        }
        return build(records: records, sessions: [])
    }

    /// One single-session run whose records carry Stryd-style developer
    /// fields: power, ground time, vertical oscillation, plus one
    /// unrecognised "Air Power" field retained as metadata.
    static func singleRunningSessionWithDeveloperFields(
        recordCount: Int = 10,
        descriptionsFollowRecords: Bool = false
    ) -> Data {
        var records: [RecordSpec] = []
        for index in 0..<recordCount {
            records.append(RecordSpec(
                offsetSeconds: UInt32(index * 10),
                coordinateStep: Int32(index) * 2_000,
                distanceMeters: Double(index) * 100,
                developerFields: [
                    DeveloperValueSpec(
                        developerDataIndex: 0,
                        fieldNumber: 0,
                        baseType: .uint16,
                        value: .uint16(UInt16(200 + index * 5))
                    ),
                    DeveloperValueSpec(
                        developerDataIndex: 0,
                        fieldNumber: 1,
                        baseType: .uint16,
                        value: .uint16(UInt16(240 + index))
                    ),
                    DeveloperValueSpec(
                        developerDataIndex: 0,
                        fieldNumber: 2,
                        baseType: .uint16,
                        value: .uint16(UInt16(8 + index % 3))
                    ),
                    DeveloperValueSpec(
                        developerDataIndex: 0,
                        fieldNumber: 3,
                        baseType: .uint16,
                        value: .uint16(UInt16(50 + index))
                    )
                ]
            ))
        }
        let end = UInt32(max(0, recordCount - 1) * 10)
        return build(
            records: records,
            sessions: [
                SessionSpec(
                    startOffsetSeconds: 0,
                    endOffsetSeconds: end,
                    elapsedSeconds: end,
                    timerSeconds: end
                )
            ],
            developerDataIDs: [
                DeveloperDataIDSpec(
                    developerDataIndex: 0,
                    applicationID: Data([
                        0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
                        0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0x01, 0x02
                    ]),
                    manufacturerID: 255,
                    applicationVersion: 0x0102_0304
                )
            ],
            fieldDescriptions: [
                FieldDescriptionSpec(
                    developerDataIndex: 0,
                    fieldDefinitionNumber: 0,
                    baseType: .uint16,
                    fieldName: "power",
                    units: "watts"
                ),
                FieldDescriptionSpec(
                    developerDataIndex: 0,
                    fieldDefinitionNumber: 1,
                    baseType: .uint16,
                    fieldName: "Ground Time",
                    units: "ms"
                ),
                FieldDescriptionSpec(
                    developerDataIndex: 0,
                    fieldDefinitionNumber: 2,
                    baseType: .uint16,
                    fieldName: "Vertical Oscillation",
                    units: "mm"
                ),
                FieldDescriptionSpec(
                    developerDataIndex: 0,
                    fieldDefinitionNumber: 3,
                    baseType: .uint16,
                    fieldName: "Air Power",
                    units: "watts"
                )
            ],
            descriptionsFollowRecords: descriptionsFollowRecords
        )
    }

    // MARK: - Message construction

    private struct DeveloperDefinition {
        let developerDataIndex: UInt8
        let fieldNumber: UInt8
        let baseType: FITBaseType

        var key: String { "\(developerDataIndex)-\(fieldNumber)" }
    }

    private struct DescriptionLookup {
        let messages: [String: FieldDescriptionMesg]
    }

    private static func descriptionLookup(
        specs: [FieldDescriptionSpec],
        messages: [FieldDescriptionMesg]
    ) -> DescriptionLookup {
        var lookup: [String: FieldDescriptionMesg] = [:]
        for (spec, message) in zip(specs, messages) {
            lookup["\(spec.developerDataIndex)-\(spec.fieldDefinitionNumber)"] = message
        }
        return DescriptionLookup(messages: lookup)
    }

    /// Union of developer fields across record specs, in first-seen order.
    private static func recordDeveloperDefinitions(
        from records: [RecordSpec]
    ) -> [DeveloperDefinition] {
        var definitions: [DeveloperDefinition] = []
        var seen = Set<String>()
        for record in records {
            for value in record.developerFields {
                let definition = DeveloperDefinition(
                    developerDataIndex: value.developerDataIndex,
                    fieldNumber: value.fieldNumber,
                    baseType: value.baseType
                )
                guard seen.insert(definition.key).inserted else { continue }
                definitions.append(definition)
            }
        }
        return definitions
    }

    private static func fieldDescriptionMessage(_ spec: FieldDescriptionSpec) -> FieldDescriptionMesg {
        configured(FieldDescriptionMesg()) { message in
            try message.setDeveloperDataIndex(spec.developerDataIndex)
            try message.setFieldDefinitionNumber(spec.fieldDefinitionNumber)
            try message.setFitBaseTypeId(
                FitBaseType(rawValue: spec.baseType.rawValue) ?? .byte
            )
            try message.setFieldName(index: 0, value: spec.fieldName)
            if let scale = spec.scale {
                try message.setScale(scale)
            }
            if let offset = spec.offset {
                try message.setOffset(offset)
            }
            if let units = spec.units {
                try message.setUnits(index: 0, value: units)
            }
            if let accumulate = spec.accumulate {
                try message.setAccumulate(accumulate)
            }
        }
    }

    private static func syntheticDescription(
        for definition: DeveloperDefinition
    ) -> FieldDescriptionMesg {
        configured(FieldDescriptionMesg()) { message in
            try message.setDeveloperDataIndex(definition.developerDataIndex)
            try message.setFieldDefinitionNumber(definition.fieldNumber)
            try message.setFitBaseTypeId(
                FitBaseType(rawValue: definition.baseType.rawValue) ?? .byte
            )
        }
    }

    private static func developerDataIDMessage(
        _ spec: DeveloperDataIDSpec
    ) -> DeveloperDataIdMesg {
        configured(DeveloperDataIdMesg()) { message in
            try message.setDeveloperDataIndex(spec.developerDataIndex)
            if let developerID = spec.developerID {
                for (index, byte) in developerID.enumerated() {
                    try message.setDeveloperId(index: index, value: byte)
                }
            }
            if let applicationID = spec.applicationID {
                for (index, byte) in applicationID.enumerated() {
                    try message.setApplicationId(index: index, value: byte)
                }
            }
            if let manufacturerID = spec.manufacturerID {
                try message.setFieldValue(
                    fieldNum: DeveloperDataIdMesg.manufacturerIdFieldNum,
                    value: manufacturerID
                )
            }
            if let applicationVersion = spec.applicationVersion {
                try message.setApplicationVersion(applicationVersion)
            }
        }
    }

    private static func bareIdentity(for index: UInt8) -> DeveloperDataIdMesg {
        configured(DeveloperDataIdMesg()) { message in
            try message.setDeveloperDataIndex(index)
        }
    }

    private static func recordMessage(
        _ spec: RecordSpec,
        developerDefinitions: [DeveloperDefinition],
        descriptionLookup: DescriptionLookup,
        identities: [DeveloperDataIdMesg],
        includePower: Bool,
        includeDynamics: Bool
    ) -> RecordMesg {
        configured(RecordMesg()) { message in
            if spec.hasValidTimestamp {
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + spec.offsetSeconds)
                )
            } else {
                try message.setFieldValue(fieldNum: RecordMesg.timestampFieldNum, value: nil)
            }
            if spec.hasValidCoordinates {
                try message.setPositionLat(baseLatitude + spec.coordinateStep)
                try message.setPositionLong(baseLongitude + spec.coordinateStep)
            } else {
                try message.setFieldValue(fieldNum: RecordMesg.positionLatFieldNum, value: nil)
                try message.setFieldValue(fieldNum: RecordMesg.positionLongFieldNum, value: nil)
            }
            try message.setAltitude(20)
            try message.setDistance(spec.distanceMeters)
            try message.setSpeed(3)

            if includePower {
                if let watts = spec.nativePowerWatts {
                    try message.setPower(watts)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.powerFieldNum, value: nil)
                }
            }

            if includeDynamics {
                let dynamics = spec.nativeDynamics ?? NativeDynamicsSpec()
                if let raw = dynamics.verticalOscillation {
                    try message.setVerticalOscillation(Double(raw) / 10)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.verticalOscillationFieldNum, value: nil)
                }
                if let raw = dynamics.stanceTimePercent {
                    try message.setStanceTimePercent(Double(raw) / 100)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.stanceTimePercentFieldNum, value: nil)
                }
                if let raw = dynamics.stanceTime {
                    try message.setStanceTime(Double(raw) / 10)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.stanceTimeFieldNum, value: nil)
                }
                if let raw = dynamics.verticalRatio {
                    try message.setVerticalRatio(Double(raw) / 100)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.verticalRatioFieldNum, value: nil)
                }
                if let raw = dynamics.stanceTimeBalance {
                    try message.setStanceTimeBalance(Double(raw) / 100)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.stanceTimeBalanceFieldNum, value: nil)
                }
                if let raw = dynamics.stepLength {
                    try message.setStepLength(Double(raw) / 10)
                } else {
                    try message.setFieldValue(fieldNum: RecordMesg.stepLengthFieldNum, value: nil)
                }
            }

            for definition in developerDefinitions {
                let value = spec.developerFields.first {
                    $0.developerDataIndex == definition.developerDataIndex
                        && $0.fieldNumber == definition.fieldNumber
                }
                let identity = identities.first {
                    $0.getDeveloperDataIndex() == definition.developerDataIndex
                } ?? bareIdentity(for: definition.developerDataIndex)
                let description = descriptionLookup.messages[definition.key]
                    ?? syntheticDescription(for: definition)
                let developerField = DeveloperField(
                    fieldDescription: description,
                    developerDataIdMesg: identity
                )
                let raw: Any = value?.value.rawValue
                    ?? invalidDeveloperValue(for: definition.baseType)
                do {
                    try developerField.addRawValue(raw)
                } catch {
                    preconditionFailure("FIT fixture developer-field encoding failed: \(error)")
                }
                message.setDeveloperField(developerField)
            }
        }
    }

    private static let baseLatitude: Int32 = 12_780_237
    private static let baseLongitude: Int32 = 1_241_516_163

    private static func invalidDeveloperValue(for baseType: FITBaseType) -> Any {
        switch baseType {
        case .uint8: UInt8.max
        case .uint16: UInt16.max
        case .sint16: Int16.max
        case .uint32: UInt32.max
        case .float32: Float32.nan
        case .float64: Float64.nan
        default: UInt8.max
        }
    }

    private static func deviceInfoMessage(_ spec: DeviceInfoSpec) -> DeviceInfoMesg {
        configured(DeviceInfoMesg()) { message in
            try message.setDeviceIndex(spec.deviceIndex)
            if let deviceType = spec.deviceType {
                try message.setDeviceType(deviceType)
            } else {
                try message.setFieldValue(fieldNum: DeviceInfoMesg.deviceTypeFieldNum, value: nil)
            }
            if let sourceType = spec.sourceType {
                if let value = SourceType(rawValue: sourceType) {
                    try message.setSourceType(value)
                } else {
                    try message.setFieldValue(
                        fieldNum: DeviceInfoMesg.sourceTypeFieldNum,
                        value: UInt8(sourceType)
                    )
                }
            } else {
                try message.setFieldValue(fieldNum: DeviceInfoMesg.sourceTypeFieldNum, value: nil)
            }
        }
    }

    private static func eventMessage(_ spec: EventSpec) -> EventMesg {
        configured(EventMesg()) { message in
            if spec.hasValidTimestamp {
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + spec.offsetSeconds)
                )
            } else {
                try message.setFieldValue(fieldNum: EventMesg.timestampFieldNum, value: nil)
            }
            try message.setEvent(.timer)
            try message.setFieldValue(
                fieldNum: EventMesg.eventTypeFieldNum,
                value: UInt8(spec.timerEventType)
            )
        }
    }

    private static func lapMessage(_ spec: LapSpec) -> LapMesg {
        configured(LapMesg()) { message in
            if let messageIndex = spec.messageIndex {
                try message.setMessageIndex(messageIndex)
            } else {
                try message.setFieldValue(fieldNum: LapMesg.messageIndexFieldNum, value: nil)
            }
            if let endOffset = spec.endOffsetSeconds {
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + endOffset)
                )
            } else {
                try message.setFieldValue(fieldNum: LapMesg.timestampFieldNum, value: nil)
            }
            if let startOffset = spec.startOffsetSeconds {
                try message.setStartTime(
                    DateTime(timestamp: baseTimestamp + startOffset)
                )
            } else {
                try message.setFieldValue(fieldNum: LapMesg.startTimeFieldNum, value: nil)
            }
            try message.setTotalElapsedTime(Double(spec.elapsedSeconds))
            try message.setTotalTimerTime(Double(spec.elapsedSeconds))
            try message.setTotalDistance(Double(spec.distanceMeters))
            if let trigger = LapTrigger(rawValue: spec.trigger) {
                try message.setLapTrigger(trigger)
            } else {
                try message.setFieldValue(
                    fieldNum: LapMesg.lapTriggerFieldNum,
                    value: UInt8(spec.trigger)
                )
            }
        }
    }

    private static func sessionMessage(_ spec: SessionSpec) -> SessionMesg {
        configured(SessionMesg()) { message in
            if let endOffset = spec.endOffsetSeconds {
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + endOffset)
                )
            } else {
                try message.setFieldValue(fieldNum: SessionMesg.timestampFieldNum, value: nil)
            }
            if let startOffset = spec.startOffsetSeconds {
                try message.setStartTime(
                    DateTime(timestamp: baseTimestamp + startOffset)
                )
            } else {
                try message.setFieldValue(fieldNum: SessionMesg.startTimeFieldNum, value: nil)
            }
            if let sport = spec.sport {
                try message.setSport(sport)
            } else {
                try message.setFieldValue(fieldNum: SessionMesg.sportFieldNum, value: nil)
            }
            try message.setFieldValue(
                fieldNum: SessionMesg.subSportFieldNum,
                value: UInt8(spec.subSport)
            )
            if let override = spec.elapsedMillisecondsOverride {
                if override == UInt32.max {
                    try message.setFieldValue(fieldNum: SessionMesg.totalElapsedTimeFieldNum, value: nil)
                } else {
                    try message.setTotalElapsedTime(Double(override) / 1_000)
                }
            } else {
                try message.setTotalElapsedTime(Double(spec.elapsedSeconds))
            }
            try message.setTotalTimerTime(Double(spec.timerSeconds))
            try message.setTotalDistance(Double(spec.distanceMeters))
            try message.setFirstLapIndex(spec.firstLapIndex)
            try message.setNumLaps(spec.numberOfLaps)
        }
    }

    private static func configured<Message: Mesg>(
        _ message: Message,
        _ configure: (Message) throws -> Void
    ) -> Message {
        do {
            try configure(message)
        } catch {
            preconditionFailure("FIT fixture message configuration failed: \(error)")
        }
        return message
    }
}
