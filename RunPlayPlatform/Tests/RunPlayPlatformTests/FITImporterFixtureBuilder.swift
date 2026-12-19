import Foundation
@testable import RunPlayCore
@testable import RunPlayPlatform

/// Builds the synthetic single-file FIT containers that `FITImporterTests`
/// imports.
///
/// The record layout differs from `FITMultiSessionFixtureBuilder`: every
/// record carries a varying altitude and speed, a heart rate and a cadence,
/// and every lap carries `total_calories`. Entirely synthetic: no real workout
/// data, coordinates, or device identifiers.
enum FITImporterFixtureBuilder {

    private static let baseTimestamp: UInt32 = 1_000_000_000
    private static let recordCount = 30

    /// 30 records at 10-second intervals (290 s, 5 km): no session, no laps.
    static func sampleRun() -> Data {
        FITMultiSessionFixtureBuilder.wrap(content: sampleRecords())
    }

    /// The same route with one running session whose elapsed and timer
    /// totals can agree or disagree with the route-derived clocks.
    static func sampleRunWithSession(elapsedSeconds: UInt32, timerSeconds: UInt32) -> Data {
        var content = sampleRecords()
        writeSessionDefinition(to: &content)
        writeSession(
            SessionSpec(elapsedSeconds: elapsedSeconds, timerSeconds: timerSeconds, numberOfLaps: 0),
            to: &content
        )
        return FITMultiSessionFixtureBuilder.wrap(content: content)
    }

    /// The same route with one session and two laps (manual, then distance).
    static func sampleRunWithLaps() -> Data {
        var content = sampleRecords()
        writeSessionDefinition(to: &content)
        writeSession(SessionSpec(numberOfLaps: 2), to: &content)

        writeLapDefinition(to: &content)
        writeLap(
            LapSpec(
                messageIndex: 0, startOffset: 0, endOffset: 140, elapsedSeconds: 140,
                distanceMeters: 2_500, calories: 180, trigger: 0
            ),
            to: &content
        )
        writeLap(
            LapSpec(
                messageIndex: 1, startOffset: 140, endOffset: 290, elapsedSeconds: 150,
                distanceMeters: 2_500, calories: 190, trigger: 2
            ),
            to: &content
        )
        return FITMultiSessionFixtureBuilder.wrap(content: content)
    }

    /// Two sessions. The selected running session writes its start time and
    /// its lap index metadata as FIT invalid values; its end time and elapsed
    /// total still establish its range. The second session is cycling. The
    /// one lap has no start time, so it reaches the timestamp fallback.
    static func multiSessionRunWithInvalidSelectedStartAndLap() -> Data {
        var content = sampleRecords()
        writeSessionDefinition(to: &content)
        writeSession(
            SessionSpec(numberOfLaps: .max, startOffset: nil, firstLapIndex: .max),
            to: &content
        )
        writeSession(
            SessionSpec(
                elapsedSeconds: 100, timerSeconds: 100, numberOfLaps: 0,
                startOffset: 1_000, endOffset: 1_100, sport: .cycling
            ),
            to: &content
        )

        writeLapDefinition(to: &content)
        writeLap(
            LapSpec(
                messageIndex: 0, startOffset: nil, endOffset: 290, elapsedSeconds: 290,
                distanceMeters: 5_000, calories: 370, trigger: 0
            ),
            to: &content
        )
        return FITMultiSessionFixtureBuilder.wrap(content: content)
    }

    /// The same route with one lap whose start, end and totals cannot
    /// establish a boundary.
    static func sampleRunWithMalformedLap() -> Data {
        var content = sampleRecords()
        writeSessionDefinition(to: &content)
        writeSession(SessionSpec(numberOfLaps: 1), to: &content)
        writeLapDefinition(to: &content)
        writeMalformedLap(to: &content)
        return FITMultiSessionFixtureBuilder.wrap(content: content)
    }

    // MARK: - Message specifications

    private struct SessionSpec {
        var elapsedSeconds: UInt32 = 290
        var timerSeconds: UInt32 = 290
        var numberOfLaps: UInt16
        /// nil writes the FIT invalid value.
        var startOffset: UInt32? = 0
        var endOffset: UInt32 = 290
        var sport: FITSport = .running
        var firstLapIndex: UInt16 = 0
    }

    private struct LapSpec {
        var messageIndex: UInt16
        /// nil writes the FIT invalid value.
        var startOffset: UInt32?
        var endOffset: UInt32
        var elapsedSeconds: UInt32
        var distanceMeters: UInt32
        var calories: UInt16
        var trigger: UInt8
    }

    // MARK: - Message writers

    private static func field(_ number: UInt8, _ size: UInt8, _ type: UInt8, to data: inout Data) {
        data.append(number)
        data.append(size)
        data.append(type)
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }

    private static func append(_ value: Int32, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }

    /// The record definition (local type 0) and the 30 records.
    private static func sampleRecords() -> Data {
        var data = Data()
        data.append(0x40)
        data.append(0x00)
        data.append(0x00)
        data.append(contentsOf: [0x14, 0x00]) // global 20 (record)
        data.append(8)
        field(253, 4, 134, to: &data) // timestamp uint32
        field(0, 4, 133, to: &data)   // position_lat sint32
        field(1, 4, 133, to: &data)   // position_long sint32
        field(2, 2, 132, to: &data)   // altitude uint16
        field(5, 4, 134, to: &data)   // distance uint32
        field(6, 2, 132, to: &data)   // speed uint16
        field(3, 1, 2, to: &data)     // heart_rate uint8
        field(4, 1, 2, to: &data)     // cadence uint8

        for index in 0..<recordCount {
            writeRecord(index: index, to: &data)
        }
        return data
    }

    private static func writeRecord(index: Int, to data: inout Data) {
        let fraction = Double(index) / Double(recordCount - 1)
        data.append(0x00)
        append(baseTimestamp + UInt32(index * 10), to: &data)
        append(Int32(12_780_237) + Int32(fraction * 500_000), to: &data)
        append(Int32(1_241_516_163) + Int32(fraction * 500_000), to: &data)
        append(UInt16((15.0 + fraction * 30 + 500) * 5), to: &data)       // 15 m to 45 m
        append(UInt32(fraction * 5_000 * 100), to: &data)                 // 0 to 5 km
        append(UInt16((3.0 + Double(index % 5) * 0.2) * 1_000), to: &data) // 3.0 to 3.8 m/s
        data.append(UInt8(120 + Int(fraction * 50)))                      // 120 to 170 bpm
        data.append(UInt8(80 + Int(fraction * 15)))                       // 80 to 95 rpm
    }

    // Sessions — local type 1
    private static func writeSessionDefinition(to data: inout Data) {
        data.append(0x41)
        data.append(0x00)
        data.append(0x00)
        data.append(contentsOf: [0x12, 0x00]) // global 18 (session)
        data.append(7)
        field(253, 4, 134, to: &data) // timestamp
        field(2, 4, 134, to: &data)   // start_time
        field(5, 1, 2, to: &data)     // sport
        field(7, 4, 134, to: &data)   // total_elapsed_time
        field(8, 4, 134, to: &data)   // total_timer_time
        field(25, 2, 132, to: &data)  // first_lap_index
        field(26, 2, 132, to: &data)  // num_laps
    }

    private static func writeSession(_ spec: SessionSpec, to data: inout Data) {
        data.append(0x01)
        append(baseTimestamp + spec.endOffset, to: &data)
        append(spec.startOffset.map { baseTimestamp + $0 } ?? UInt32.max, to: &data)
        data.append(spec.sport.rawValue)
        append(spec.elapsedSeconds * 1_000, to: &data)
        append(spec.timerSeconds * 1_000, to: &data)
        append(spec.firstLapIndex, to: &data)
        append(spec.numberOfLaps, to: &data)
    }

    // Laps — local type 2
    private static func writeLapDefinition(to data: inout Data) {
        data.append(0x42)
        data.append(0x00)
        data.append(0x00)
        data.append(contentsOf: [0x13, 0x00]) // global 19 (lap)
        data.append(8)
        field(254, 2, 132, to: &data) // message_index
        field(253, 4, 134, to: &data) // timestamp
        field(2, 4, 134, to: &data)   // start_time
        field(7, 4, 134, to: &data)   // total_elapsed_time
        field(8, 4, 134, to: &data)   // total_timer_time
        field(9, 4, 134, to: &data)   // total_distance
        field(11, 2, 132, to: &data)  // total_calories
        field(24, 1, 0, to: &data)    // lap_trigger (enum)
    }

    private static func writeLap(_ spec: LapSpec, to data: inout Data) {
        data.append(0x02)
        append(spec.messageIndex, to: &data)
        append(baseTimestamp + spec.endOffset, to: &data)
        append(spec.startOffset.map { baseTimestamp + $0 } ?? UInt32.max, to: &data)
        append(spec.elapsedSeconds * 1_000, to: &data)
        append(spec.elapsedSeconds * 1_000, to: &data)
        append(spec.distanceMeters * 100, to: &data)
        append(spec.calories, to: &data)
        data.append(spec.trigger)
    }

    /// A lap with invalid end and start timestamps and zero totals.
    private static func writeMalformedLap(to data: inout Data) {
        data.append(0x02)
        append(UInt16(0), to: &data)      // message_index
        append(UInt32.max, to: &data)     // timestamp: invalid
        append(UInt32.max, to: &data)     // start_time: invalid
        append(UInt32(0), to: &data)      // total_elapsed_time
        append(UInt32(0), to: &data)      // total_timer_time
        append(UInt32(0), to: &data)      // total_distance
        append(UInt16(0), to: &data)      // total_calories
        data.append(0)                    // manual trigger
    }
}
