import FITSwiftSDK
import Foundation
@testable import RunPlayCore

/// Builds the synthetic single-file FIT containers that `FITImporterTests`
/// imports with the Garmin FIT SDK Encoder.
///
/// The record layout differs from `FITMultiSessionFixtureBuilder`: every
/// record carries a varying altitude and speed, a heart rate and a cadence,
/// and every lap carries `total_calories`. Entirely synthetic: no real workout
/// data, coordinates, or device identifiers.
enum FITImporterFixtureBuilder {

    private static let baseTimestamp: UInt32 = 1_000_000_000
    private static let recordCount = 30
    private static let baseLatitude: Int32 = 12_780_237
    private static let baseLongitude: Int32 = 1_241_516_163

    /// 30 records at 10-second intervals (290 s, 5 km): no session, no laps.
    static func sampleRun() -> Data {
        encode(records: sampleRecords())
    }

    /// The same route with one running session whose elapsed and timer
    /// totals can agree or disagree with the route-derived clocks.
    static func sampleRunWithSession(elapsedSeconds: UInt32, timerSeconds: UInt32) -> Data {
        var messages: [Mesg] = sampleRecords()
        messages.append(session(
            elapsedSeconds: elapsedSeconds,
            timerSeconds: timerSeconds,
            numberOfLaps: 0
        ))
        return encode(messages)
    }

    /// The same route as one cycling session, which the importer refuses.
    static func sampleRide() -> Data {
        var messages: [Mesg] = sampleRecords()
        messages.append(session(numberOfLaps: 0, sport: .cycling))
        return encode(messages)
    }

    /// The same route with one session and two laps (manual, then distance).
    static func sampleRunWithLaps() -> Data {
        var messages: [Mesg] = sampleRecords()
        messages.append(session(numberOfLaps: 2))
        messages.append(lap(
            messageIndex: 0,
            startOffset: 0,
            endOffset: 140,
            elapsedSeconds: 140,
            distanceMeters: 2_500,
            calories: 180,
            trigger: .manual
        ))
        messages.append(lap(
            messageIndex: 1,
            startOffset: 140,
            endOffset: 290,
            elapsedSeconds: 150,
            distanceMeters: 2_500,
            calories: 190,
            trigger: .distance
        ))
        return encode(messages)
    }

    /// Two sessions. The selected running session writes its start time and
    /// its lap index metadata as FIT invalid values; its end time and elapsed
    /// total still establish its range. The second session is cycling. The
    /// one lap has no start time, so it reaches the timestamp fallback.
    static func multiSessionRunWithInvalidSelectedStartAndLap() -> Data {
        var messages: [Mesg] = sampleRecords()
        messages.append(session(
            numberOfLaps: .max,
            startOffset: nil,
            firstLapIndex: .max
        ))
        messages.append(session(
            elapsedSeconds: 100,
            timerSeconds: 100,
            numberOfLaps: 0,
            startOffset: 1_000,
            endOffset: 1_100,
            sport: .cycling
        ))
        messages.append(lap(
            messageIndex: 0,
            startOffset: nil,
            endOffset: 290,
            elapsedSeconds: 290,
            distanceMeters: 5_000,
            calories: 370,
            trigger: .manual
        ))
        return encode(messages)
    }

    /// The same route with one lap whose start, end and totals cannot
    /// establish a boundary.
    static func sampleRunWithMalformedLap() -> Data {
        var messages: [Mesg] = sampleRecords()
        messages.append(session(numberOfLaps: 1))
        messages.append(configured(LapMesg()) { message in
            try message.setMessageIndex(0)
            try message.setFieldValue(fieldNum: LapMesg.timestampFieldNum, value: nil)
            try message.setFieldValue(fieldNum: LapMesg.startTimeFieldNum, value: nil)
            try message.setTotalElapsedTime(0)
            try message.setTotalTimerTime(0)
            try message.setTotalDistance(0)
            try message.setTotalCalories(0)
            try message.setLapTrigger(.manual)
        })
        return encode(messages)
    }

    // MARK: - Message builders

    private static func sampleRecords() -> [RecordMesg] {
        (0..<recordCount).map { index in
            let fraction = Double(index) / Double(recordCount - 1)
            return configured(RecordMesg()) { message in
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + UInt32(index * 10))
                )
                try message.setPositionLat(baseLatitude + Int32(fraction * 500_000))
                try message.setPositionLong(baseLongitude + Int32(fraction * 500_000))
                try message.setAltitude(15.0 + fraction * 30)
                try message.setDistance(fraction * 5_000)
                try message.setSpeed(3.0 + Double(index % 5) * 0.2)
                try message.setHeartRate(UInt8(120 + Int(fraction * 50)))
                try message.setCadence(UInt8(80 + Int(fraction * 15)))
            }
        }
    }

    private static func session(
        elapsedSeconds: UInt32 = 290,
        timerSeconds: UInt32 = 290,
        numberOfLaps: UInt16,
        startOffset: UInt32? = 0,
        endOffset: UInt32 = 290,
        sport: Sport = .running,
        firstLapIndex: UInt16 = 0
    ) -> SessionMesg {
        configured(SessionMesg()) { message in
            try message.setTimestamp(DateTime(timestamp: baseTimestamp + endOffset))
            if let startOffset {
                try message.setStartTime(DateTime(timestamp: baseTimestamp + startOffset))
            } else {
                try message.setFieldValue(fieldNum: SessionMesg.startTimeFieldNum, value: nil)
            }
            try message.setSport(sport)
            try message.setTotalElapsedTime(Double(elapsedSeconds))
            try message.setTotalTimerTime(Double(timerSeconds))
            try message.setFirstLapIndex(firstLapIndex)
            try message.setNumLaps(numberOfLaps)
        }
    }

    private static func lap(
        messageIndex: UInt16,
        startOffset: UInt32?,
        endOffset: UInt32,
        elapsedSeconds: UInt32,
        distanceMeters: UInt32,
        calories: UInt16,
        trigger: LapTrigger
    ) -> LapMesg {
        configured(LapMesg()) { message in
            try message.setMessageIndex(messageIndex)
            try message.setTimestamp(DateTime(timestamp: baseTimestamp + endOffset))
            if let startOffset {
                try message.setStartTime(DateTime(timestamp: baseTimestamp + startOffset))
            } else {
                try message.setFieldValue(fieldNum: LapMesg.startTimeFieldNum, value: nil)
            }
            try message.setTotalElapsedTime(Double(elapsedSeconds))
            try message.setTotalTimerTime(Double(elapsedSeconds))
            try message.setTotalDistance(Double(distanceMeters))
            try message.setTotalCalories(calories)
            try message.setLapTrigger(trigger)
        }
    }

    private static func encode<Messages: Sequence>(_ messages: Messages) -> Data
    where Messages.Element: Mesg {
        let encoder = Encoder()
        for message in messages {
            encoder.write(mesg: message)
        }
        return encoder.close()
    }

    private static func encode(records: [RecordMesg]) -> Data {
        encode(records as [Mesg])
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
