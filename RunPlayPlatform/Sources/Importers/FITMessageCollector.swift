import FITSwiftSDK
import Foundation
import RunPlayCore

/// Receives the messages Garmin's FIT SDK decodes and keeps the ones the
/// importer uses, as raw (unscaled) values, in `FITDecodedFile`.
///
/// It also enforces the parser's limits, which the SDK does not have: it
/// throws from the listener callbacks, and the SDK passes that error out of
/// `Decoder.read()`.
final class FITMessageCollector: MesgListener, MesgDefinitionListener {
    private(set) var decodedFile = FITDecodedFile()
    private(set) var droppedDeveloperFieldValueCount = 0

    private let isCancelled: () -> Bool
    private let maximumDecodedMessageCount: Int
    private var messageCount = 0
    private var definitionCount = 0
    private var retainedDeveloperFieldValueCount = 0

    init(isCancelled: @escaping () -> Bool, maximumDecodedMessageCount: Int) {
        self.isCancelled = isCancelled
        self.maximumDecodedMessageCount = maximumDecodedMessageCount
    }

    func onMesgDefinition(_ mesgDefinition: MesgDefinition) throws {
        definitionCount += 1
        guard definitionCount <= FITParser.maxDefinitions else {
            throw FITError.corruptedData(
                platformLocalized("Definition count exceeds maximum of \(FITParser.maxDefinitions)")
            )
        }
        let developerFieldCount = mesgDefinition.developerFieldDefinitions.count
        guard developerFieldCount <= FITParser.maxDeveloperFieldCount else {
            throw FITError.corruptedData(
                platformLocalized("Developer field count must be between 1 and \(FITParser.maxDeveloperFieldCount); received \(developerFieldCount)")
            )
        }
    }

    func onMesg(_ mesg: Mesg) throws {
        if messageCount % FITParser.cancellationCheckInterval == 0 && isCancelled() {
            throw CancellationError()
        }
        messageCount += 1
        guard messageCount <= maximumDecodedMessageCount else {
            throw FITError.corruptedData(
                platformLocalized("Decoded message count exceeds maximum of \(maximumDecodedMessageCount)")
            )
        }
        append(mesg)
    }

    // MARK: - Message mapping

    // #lizard forgives(cyclomatic_complexity): one case per supported message.
    private func append(_ mesg: Mesg) {
        switch mesg.mesgNum {
        case MesgNum.fileId.rawValue:
            let message = Self.fileID(mesg)
            decodedFile.fileID = message
            decodedFile.orderedMessages.append(.fileID(message))
        case MesgNum.record.rawValue:
            let record = record(mesg)
            decodedFile.records.append(record)
            decodedFile.orderedMessages.append(.record(record))
        case MesgNum.event.rawValue:
            let event = Self.event(mesg)
            decodedFile.events.append(event)
            decodedFile.orderedMessages.append(.event(event))
        case MesgNum.lap.rawValue:
            let lap = Self.lap(mesg)
            decodedFile.laps.append(lap)
            decodedFile.orderedMessages.append(.lap(lap))
        case MesgNum.session.rawValue:
            let session = Self.session(mesg)
            decodedFile.sessions.append(session)
            decodedFile.orderedMessages.append(.session(session))
        case MesgNum.activity.rawValue:
            let activity = Self.activity(mesg)
            decodedFile.activities.append(activity)
            decodedFile.orderedMessages.append(.activity(activity))
        case MesgNum.deviceInfo.rawValue:
            let deviceInfo = Self.deviceInfo(mesg)
            decodedFile.deviceInfo.append(deviceInfo)
            decodedFile.orderedMessages.append(.deviceInfo(deviceInfo))
        case MesgNum.fieldDescription.rawValue:
            guard decodedFile.fieldDescriptions.count < FITParser.maxFieldDescriptions else {
                decodedFile.droppedFieldDescriptionCount += 1
                return
            }
            let description = Self.fieldDescription(mesg)
            decodedFile.fieldDescriptions.append(description)
            decodedFile.orderedMessages.append(.fieldDescription(description))
        case MesgNum.developerDataId.rawValue:
            let identity = Self.developerDataID(mesg)
            decodedFile.developerDataIDs.append(identity)
            decodedFile.orderedMessages.append(.developerDataID(identity))
        default:
            break
        }
    }

    private static func fileID(_ mesg: Mesg) -> FITFileIDMessage {
        var message = FITFileIDMessage()
        message.type = mesg.fitRaw(FileIdMesg.typeFieldNum)
        message.manufacturer = mesg.fitRaw(FileIdMesg.manufacturerFieldNum)
        message.product = mesg.fitRaw(FileIdMesg.productFieldNum)
        message.serialNumber = mesg.fitRaw(FileIdMesg.serialNumberFieldNum)
        message.timeCreated = mesg.fitRaw(FileIdMesg.timeCreatedFieldNum)
        message.number = mesg.fitRaw(FileIdMesg.numberFieldNum)
        return message
    }

    private func record(_ mesg: Mesg) -> FITRecordMessage {
        var record = FITRecordMessage()
        record.timestamp = mesg.fitRaw(RecordMesg.timestampFieldNum)
        record.positionLat = mesg.fitRaw(RecordMesg.positionLatFieldNum)
        record.positionLong = mesg.fitRaw(RecordMesg.positionLongFieldNum)
        record.altitude = mesg.fitRaw(RecordMesg.altitudeFieldNum)
        record.enhancedAltitude = mesg.fitRaw(RecordMesg.enhancedAltitudeFieldNum)
        record.distance = mesg.fitRaw(RecordMesg.distanceFieldNum)
        record.speed = mesg.fitRaw(RecordMesg.speedFieldNum)
        record.enhancedSpeed = mesg.fitRaw(RecordMesg.enhancedSpeedFieldNum)
        record.heartRate = mesg.fitRaw(RecordMesg.heartRateFieldNum)
        record.cadence = mesg.fitRaw(RecordMesg.cadenceFieldNum)
        record.power = mesg.fitRaw(RecordMesg.powerFieldNum)
        record.verticalOscillation = mesg.fitRaw(RecordMesg.verticalOscillationFieldNum)
        record.stanceTimePercent = mesg.fitRaw(RecordMesg.stanceTimePercentFieldNum)
        record.stanceTime = mesg.fitRaw(RecordMesg.stanceTimeFieldNum)
        record.verticalRatio = mesg.fitRaw(RecordMesg.verticalRatioFieldNum)
        record.stanceTimeBalance = mesg.fitRaw(RecordMesg.stanceTimeBalanceFieldNum)
        record.stepLength = mesg.fitRaw(RecordMesg.stepLengthFieldNum)
        record.temperature = mesg.fitRaw(RecordMesg.temperatureFieldNum)
        record.developerFields = developerFieldValues(mesg)
        return record
    }

    /// The record's developer values, within the file-wide retention budget.
    private func developerFieldValues(_ mesg: Mesg) -> [FITRecordDeveloperFieldValue] {
        var values: [FITRecordDeveloperFieldValue] = []
        for field in mesg.developerFields {
            guard retainedDeveloperFieldValueCount < FITParser.maxRetainedDeveloperFieldValues else {
                droppedDeveloperFieldValueCount += 1
                continue
            }
            retainedDeveloperFieldValueCount += 1
            let definition = field.developerFieldDefinition
            let rawValue = field.getValue(index: 0) == nil
                ? nil : Double(fitNumeric: field.getRawValue(index: 0))
            // The description the SDK decoded this value with, which a later
            // redescription of the field does not change.
            let bound = definition.fieldDescriptionMesg
            values.append(FITRecordDeveloperFieldValue(
                developerDataIndex: definition.developerDataIndex,
                fieldNumber: definition.fieldDefinitionNumber,
                rawValue: rawValue,
                boundScaling: bound.map { FITDeveloperFieldScaling(scale: $0.getScale(), offset: $0.getOffset()) }
            ))
        }
        return values
    }

    private static func event(_ mesg: Mesg) -> FITEventMessage {
        var event = FITEventMessage()
        event.timestamp = mesg.fitRaw(EventMesg.timestampFieldNum)
        event.event = mesg.fitRaw(EventMesg.eventFieldNum)
        event.eventType = mesg.fitRaw(EventMesg.eventTypeFieldNum)
        event.eventGroup = mesg.fitRaw(EventMesg.eventGroupFieldNum)
        return event
    }

    private static func lap(_ mesg: Mesg) -> FITLapMessage {
        var lap = FITLapMessage()
        lap.messageIndex = mesg.fitRaw(LapMesg.messageIndexFieldNum)
        lap.timestamp = mesg.fitRaw(LapMesg.timestampFieldNum)
        lap.startTime = mesg.fitRaw(LapMesg.startTimeFieldNum)
        lap.startPositionLat = mesg.fitRaw(LapMesg.startPositionLatFieldNum)
        lap.startPositionLong = mesg.fitRaw(LapMesg.startPositionLongFieldNum)
        lap.endPositionLat = mesg.fitRaw(LapMesg.endPositionLatFieldNum)
        lap.endPositionLong = mesg.fitRaw(LapMesg.endPositionLongFieldNum)
        lap.totalElapsedTime = mesg.fitRaw(LapMesg.totalElapsedTimeFieldNum)
        lap.totalTimerTime = mesg.fitRaw(LapMesg.totalTimerTimeFieldNum)
        lap.totalDistance = mesg.fitRaw(LapMesg.totalDistanceFieldNum)
        lap.totalCalories = mesg.fitRaw(LapMesg.totalCaloriesFieldNum)
        lap.totalAscent = mesg.fitRaw(LapMesg.totalAscentFieldNum)
        lap.totalDescent = mesg.fitRaw(LapMesg.totalDescentFieldNum)
        lap.averageSpeed = mesg.fitRaw(LapMesg.avgSpeedFieldNum)
        lap.maximumSpeed = mesg.fitRaw(LapMesg.maxSpeedFieldNum)
        lap.enhancedAverageSpeed = mesg.fitRaw(LapMesg.enhancedAvgSpeedFieldNum)
        lap.enhancedMaximumSpeed = mesg.fitRaw(LapMesg.enhancedMaxSpeedFieldNum)
        lap.averageHeartRate = mesg.fitRaw(LapMesg.avgHeartRateFieldNum)
        lap.maximumHeartRate = mesg.fitRaw(LapMesg.maxHeartRateFieldNum)
        lap.averageCadence = mesg.fitRaw(LapMesg.avgCadenceFieldNum)
        lap.event = mesg.fitRaw(LapMesg.eventFieldNum)
        lap.eventType = mesg.fitRaw(LapMesg.eventTypeFieldNum)
        lap.eventGroup = mesg.fitRaw(LapMesg.eventGroupFieldNum)
        lap.lapTrigger = mesg.fitRaw(LapMesg.lapTriggerFieldNum)
        lap.sport = mesg.fitRaw(LapMesg.sportFieldNum)
        return lap
    }

    private static func session(_ mesg: Mesg) -> FITSessionMessage {
        var session = FITSessionMessage()
        session.timestamp = mesg.fitRaw(SessionMesg.timestampFieldNum)
        session.startTime = mesg.fitRaw(SessionMesg.startTimeFieldNum)
        session.startPositionLat = mesg.fitRaw(SessionMesg.startPositionLatFieldNum)
        session.startPositionLong = mesg.fitRaw(SessionMesg.startPositionLongFieldNum)
        session.sport = mesg.fitRaw(SessionMesg.sportFieldNum)
        session.subSport = mesg.fitRaw(SessionMesg.subSportFieldNum)
        session.totalElapsedTime = mesg.fitRaw(SessionMesg.totalElapsedTimeFieldNum)
        session.totalTimerTime = mesg.fitRaw(SessionMesg.totalTimerTimeFieldNum)
        session.totalDistance = mesg.fitRaw(SessionMesg.totalDistanceFieldNum)
        session.totalAscent = mesg.fitRaw(SessionMesg.totalAscentFieldNum)
        session.totalDescent = mesg.fitRaw(SessionMesg.totalDescentFieldNum)
        session.averageSpeed = mesg.fitRaw(SessionMesg.avgSpeedFieldNum)
        session.maximumSpeed = mesg.fitRaw(SessionMesg.maxSpeedFieldNum)
        session.averageHeartRate = mesg.fitRaw(SessionMesg.avgHeartRateFieldNum)
        session.maximumHeartRate = mesg.fitRaw(SessionMesg.maxHeartRateFieldNum)
        session.averageCadence = mesg.fitRaw(SessionMesg.avgCadenceFieldNum)
        session.event = mesg.fitRaw(SessionMesg.eventFieldNum)
        session.eventType = mesg.fitRaw(SessionMesg.eventTypeFieldNum)
        session.firstLapIndex = mesg.fitRaw(SessionMesg.firstLapIndexFieldNum)
        session.numberOfLaps = mesg.fitRaw(SessionMesg.numLapsFieldNum)
        session.eventGroup = mesg.fitRaw(SessionMesg.eventGroupFieldNum)
        session.trigger = mesg.fitRaw(SessionMesg.triggerFieldNum)
        session.necLong = mesg.fitRaw(SessionMesg.necLongFieldNum)
        session.necLat = mesg.fitRaw(SessionMesg.necLatFieldNum)
        session.swcLong = mesg.fitRaw(SessionMesg.swcLongFieldNum)
        session.swcLat = mesg.fitRaw(SessionMesg.swcLatFieldNum)
        return session
    }

    private static func activity(_ mesg: Mesg) -> FITActivityMessage {
        var activity = FITActivityMessage()
        activity.timestamp = mesg.fitRaw(ActivityMesg.timestampFieldNum)
        activity.totalTimerTime = mesg.fitRaw(ActivityMesg.totalTimerTimeFieldNum)
        activity.localTimestamp = mesg.fitRaw(ActivityMesg.localTimestampFieldNum)
        activity.numSessions = mesg.fitRaw(ActivityMesg.numSessionsFieldNum)
        activity.type = mesg.fitRaw(ActivityMesg.typeFieldNum)
        activity.event = mesg.fitRaw(ActivityMesg.eventFieldNum)
        activity.eventType = mesg.fitRaw(ActivityMesg.eventTypeFieldNum)
        activity.eventGroup = mesg.fitRaw(ActivityMesg.eventGroupFieldNum)
        return activity
    }

    private static func deviceInfo(_ mesg: Mesg) -> FITDeviceInfoMessage {
        var deviceInfo = FITDeviceInfoMessage()
        deviceInfo.timestamp = mesg.fitRaw(DeviceInfoMesg.timestampFieldNum)
        deviceInfo.serialNumber = mesg.fitRaw(DeviceInfoMesg.serialNumberFieldNum)
        deviceInfo.manufacturer = mesg.fitRaw(DeviceInfoMesg.manufacturerFieldNum)
        deviceInfo.product = mesg.fitRaw(DeviceInfoMesg.productFieldNum)
        deviceInfo.softwareVersion = mesg.fitRaw(DeviceInfoMesg.softwareVersionFieldNum)
        deviceInfo.hardwareVersion = mesg.fitRaw(DeviceInfoMesg.hardwareVersionFieldNum)
        deviceInfo.deviceIndex = mesg.fitRaw(DeviceInfoMesg.deviceIndexFieldNum)
        deviceInfo.deviceType = mesg.fitRaw(DeviceInfoMesg.deviceTypeFieldNum)
        deviceInfo.sourceType = mesg.fitRaw(DeviceInfoMesg.sourceTypeFieldNum)
        deviceInfo.productName = mesg.fitRaw(DeviceInfoMesg.productNameFieldNum)
        return deviceInfo
    }

    private static func fieldDescription(_ mesg: Mesg) -> FITFieldDescriptionMessage {
        var message = FITFieldDescriptionMessage()
        message.developerDataIndex = mesg.fitRaw(FieldDescriptionMesg.developerDataIndexFieldNum)
        message.fieldDefinitionNumber = mesg.fitRaw(FieldDescriptionMesg.fieldDefinitionNumberFieldNum)
        message.baseTypeID = mesg.fitRaw(FieldDescriptionMesg.fitBaseTypeIdFieldNum)
        message.fieldName = mesg.fitRaw(FieldDescriptionMesg.fieldNameFieldNum)
        message.array = mesg.fitRaw(FieldDescriptionMesg.arrayFieldNum)
        message.components = mesg.fitRaw(FieldDescriptionMesg.componentsFieldNum)
        message.scale = mesg.fitRaw(FieldDescriptionMesg.scaleFieldNum)
        message.offset = mesg.fitRaw(FieldDescriptionMesg.offsetFieldNum)
        message.units = mesg.fitRaw(FieldDescriptionMesg.unitsFieldNum)
        message.bits = mesg.fitRaw(FieldDescriptionMesg.bitsFieldNum)
        message.accumulate = mesg.fitRaw(FieldDescriptionMesg.accumulateFieldNum)
        message.baseUnitID = mesg.fitRaw(FieldDescriptionMesg.fitBaseUnitIdFieldNum)
        message.nativeMesgNum = mesg.fitRaw(FieldDescriptionMesg.nativeMesgNumFieldNum)
        message.nativeFieldNum = mesg.fitRaw(FieldDescriptionMesg.nativeFieldNumFieldNum)
        return message
    }

    private static func developerDataID(_ mesg: Mesg) -> FITDeveloperDataIDMessage {
        var message = FITDeveloperDataIDMessage()
        message.developerID = mesg.fitBytes(DeveloperDataIdMesg.developerIdFieldNum)
        message.applicationID = mesg.fitBytes(DeveloperDataIdMesg.applicationIdFieldNum)
        message.manufacturerID = mesg.fitRaw(DeveloperDataIdMesg.manufacturerIdFieldNum)
        message.developerDataIndex = mesg.fitRaw(DeveloperDataIdMesg.developerDataIndexFieldNum)
        message.applicationVersion = mesg.fitRaw(DeveloperDataIdMesg.applicationVersionFieldNum)
        return message
    }
}

extension Mesg {
    /// The first value of a field as the SDK stores it, unscaled, or nil when
    /// the field is absent, holds its base type's invalid value, or has
    /// another type. `getValue` applies the SDK's validity check;
    /// `getRawValue` skips scale and offset.
    fileprivate func fitRaw<T>(_ fieldNum: UInt8, as _: T.Type = T.self) -> T? {
        guard let field = getField(fieldNum: fieldNum), field.getValue(index: 0) != nil else {
            return nil
        }
        return field.getRawValue(index: 0) as? T
    }

    /// A byte-array field, or nil when it is absent or every byte is 0xFF.
    fileprivate func fitBytes(_ fieldNum: UInt8) -> Data? {
        guard let field = getField(fieldNum: fieldNum) else { return nil }
        var bytes: [UInt8] = []
        while let byte = field.getRawValue(index: bytes.count) as? UInt8 {
            bytes.append(byte)
        }
        guard !bytes.isEmpty, !bytes.allSatisfy({ $0 == 0xFF }) else { return nil }
        return Data(bytes)
    }
}

extension Double {
    /// A numeric SDK value as a Double; nil for strings and other types.
    fileprivate init?(fitNumeric value: Any?) {
        switch value {
        case let value as UInt8: self = Double(value)
        case let value as Int8: self = Double(value)
        case let value as UInt16: self = Double(value)
        case let value as Int16: self = Double(value)
        case let value as UInt32: self = Double(value)
        case let value as Int32: self = Double(value)
        case let value as UInt64: self = Double(value)
        case let value as Int64: self = Double(value)
        case let value as Float32: self = Double(value)
        case let value as Float64: self = value
        default: return nil
        }
    }
}
