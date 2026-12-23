import FITSwiftSDK
import Foundation

/// Builds FIT binary data for the app-level FIT import tests with the Garmin
/// FIT SDK Encoder. Only `buildInvalidDataType` deliberately hand-assembles
/// malformed bytes; the valid containers are encoded by the SDK.
struct FITFixtureBuilder {

    private static let baseTimestamp: UInt32 = 1_000_000_000
    private static let baseLatitude: Int32 = 12_780_237
    private static let baseLongitude: Int32 = 1_241_516_163

    /// Build a 30-record route with one selected running session whose
    /// elapsed and timer totals can validate (or intentionally disagree
    /// with) the route-derived clocks.
    static func buildSampleRunWithSession(
        elapsedSeconds: UInt32,
        timerSeconds: UInt32
    ) -> Data {
        let recordCount = 30
        var messages: [Mesg] = (0..<recordCount).map { index in
            let fraction = Double(index) / Double(recordCount - 1)
            return configured(RecordMesg()) { message in
                try message.setTimestamp(
                    DateTime(timestamp: baseTimestamp + UInt32(index * 10))
                )
                try message.setPositionLat(
                    baseLatitude + Int32(fraction * 500_000)
                )
                try message.setPositionLong(
                    baseLongitude + Int32(fraction * 500_000)
                )
                try message.setAltitude(15.0 + fraction * 30)
                try message.setDistance(fraction * 5_000)
                try message.setSpeed(3.0 + Double(index % 5) * 0.2)
                try message.setHeartRate(UInt8(120 + Int(fraction * 50)))
                try message.setCadence(UInt8(80 + Int(fraction * 15)))
            }
        }
        messages.append(session(
            elapsedSeconds: elapsedSeconds,
            timerSeconds: timerSeconds,
            numberOfLaps: 0,
            startOffset: 0,
            endOffset: 290
        ))
        return encode(messages)
    }

    /// Build a FIT file with invalid data type. Deliberately hand-assembled:
    /// this is malformed input, not a valid FIT container.
    static func buildInvalidDataType() -> Data {
        var data = Data()
        data.append(14) // header length
        data.append(16) // protocol version
        data.append(contentsOf: [0x00, 0x00]) // profile version
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // data size
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // Invalid data type
        data.append(contentsOf: [0x00, 0x00]) // CRC
        return data
    }

    /// Build a FIT file containing two sequential, non-overlapping running
    /// sessions with disjoint routes. Used to exercise the review flow.
    static func buildTwoRunningSessions() -> Data {
        var messages: [Mesg] = offsetRecords(startOffset: 0, endOffset: 1_000)
        messages.append(session(
            elapsedSeconds: 90,
            timerSeconds: 90,
            numberOfLaps: 0,
            startOffset: 0,
            endOffset: 90
        ))
        messages.append(session(
            elapsedSeconds: 90,
            timerSeconds: 90,
            numberOfLaps: 0,
            startOffset: 1_000,
            endOffset: 1_090
        ))
        return encode(messages)
    }

    /// Two sessions where the second is a cycling activity.
    static func buildRunningPlusCyclingSessions() -> Data {
        var messages: [Mesg] = offsetRecords(startOffset: 0, endOffset: 1_000)
        messages.append(session(
            elapsedSeconds: 90,
            timerSeconds: 90,
            numberOfLaps: 0,
            startOffset: 0,
            endOffset: 90
        ))
        messages.append(session(
            elapsedSeconds: 90,
            timerSeconds: 90,
            numberOfLaps: 0,
            startOffset: 1_000,
            endOffset: 1_090,
            sport: .cycling
        ))
        return encode(messages)
    }

    // MARK: - Private Helpers

    private static func offsetRecords(
        startOffset: UInt32,
        endOffset: UInt32
    ) -> [RecordMesg] {
        let perSession = 10
        var records: [RecordMesg] = []
        for index in 0..<perSession {
            records.append(offsetRecord(
                timestampOffset: startOffset + UInt32(index * 10),
                coordinateOffset: Int32(index) * 2_000
            ))
        }
        for index in 0..<perSession {
            records.append(offsetRecord(
                timestampOffset: endOffset + UInt32(index * 10),
                coordinateOffset: 500_000 + Int32(index) * 2_000
            ))
        }
        return records
    }

    /// Record with explicit time and coordinate offsets so several sessions
    /// can occupy distinct time windows and distinct geography.
    private static func offsetRecord(
        timestampOffset: UInt32,
        coordinateOffset: Int32
    ) -> RecordMesg {
        let rawDistance = UInt32(Double(coordinateOffset) / 20.0)
        return configured(RecordMesg()) { message in
            try message.setTimestamp(
                DateTime(timestamp: baseTimestamp + timestampOffset)
            )
            try message.setPositionLat(baseLatitude + coordinateOffset)
            try message.setPositionLong(baseLongitude + coordinateOffset)
            try message.setAltitude(20)
            try message.setDistance(Double(rawDistance) / 100.0)
            try message.setSpeed(3)
            try message.setHeartRate(140)
            try message.setCadence(85)
        }
    }

    private static func session(
        elapsedSeconds: UInt32,
        timerSeconds: UInt32,
        numberOfLaps: UInt16,
        startOffset: UInt32,
        endOffset: UInt32,
        sport: Sport = .running
    ) -> SessionMesg {
        configured(SessionMesg()) { message in
            try message.setTimestamp(DateTime(timestamp: baseTimestamp + endOffset))
            try message.setStartTime(DateTime(timestamp: baseTimestamp + startOffset))
            try message.setSport(sport)
            try message.setTotalElapsedTime(Double(elapsedSeconds))
            try message.setTotalTimerTime(Double(timerSeconds))
            try message.setFirstLapIndex(0)
            try message.setNumLaps(numberOfLaps)
        }
    }

    private static func encode(_ messages: [Mesg]) -> Data {
        let encoder = Encoder()
        for message in messages {
            encoder.write(mesg: message)
        }
        return encoder.close()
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
