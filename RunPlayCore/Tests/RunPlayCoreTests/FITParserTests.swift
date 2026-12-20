@testable import RunPlayCore
import Foundation
import RunPlayFITTestSupport
import Testing

@Suite struct FITParserTests {

    @Test func testNegativeFITCoordinatesUseBitPatternSemantics() throws {
        let data = Self.fitData(records: [
            (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            (timestamp: 1_010, latDegrees: 37.7750, lonDegrees: -122.4195, distanceMeters: 20)
        ])

        let decoded = try FITParser.parse(data: data)
        let points = try FITDecoder.decode(decodedFile: decoded)

        #expect(points.count == 2)
        #expect(points[0].latitude > 0)
        #expect(points[0].longitude < 0)
        #expect(points[1].distanceFromStartMeters > points[0].distanceFromStartMeters)
    }

    @Test func testZeroHeaderCRCSkipsValidation() throws {
        // Header CRC of 0x0000 means "not computed" — parser should skip the check
        let data = Self.fitData(
            records: [
                (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0)
            ],
            zeroHeaderCRC: true
        )

        // Should not throw — 0x0000 header CRC is treated as absent
        let decoded = try FITParser.parse(data: data)
        #expect(decoded.records.count == 1)
    }

    @Test func testCorruptHeaderCRCThrows() {
        var data = Self.fitData(records: [
            (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0)
        ])
        // Flip a byte in the header CRC, then rewrite the file CRC (which
        // covers the header) so only the header CRC is wrong.
        data[12] ^= 0xFF
        let fileCRC = FITTestCRC.crc16(over: data[0..<(data.count - 2)])
        data[data.count - 2] = UInt8(fileCRC & 0xFF)
        data[data.count - 1] = UInt8(fileCRC >> 8)

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data)
        }
        if let error {
            if case FITError.crcMismatch = error {} else {
                Issue.record("Expected crcMismatch, got \(error)")
            }
        }
    }

    @Test func testCorruptFileCRCThrows() {
        var data = Self.fitData(records: [
            (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0)
        ])
        // Flip a byte in the file CRC (last 2 bytes)
        data[data.count - 1] ^= 0xFF

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data)
        }
        if let error {
            if case FITError.crcMismatch = error {} else {
                Issue.record("Expected crcMismatch, got \(error)")
            }
        }
    }

    @Test func testTrailingBytesAfterFileCRCThrows() {
        var data = Self.fitData(records: [
            (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0)
        ])
        data.append(0x00)

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data)
        }
        if let error {
            if case FITError.corruptedData = error {} else {
                Issue.record("Expected corruptedData, got \(error)")
            }
        }
    }

    @Test func testTruncatedDataThrows() {
        var data = Self.fitData(records: [
            (timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0)
        ])
        // Truncate before the file CRC
        data = data.prefix(data.count - 4)

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data)
        }
        if let error {
            if case FITError.unexpectedEndOfFile = error {} else {
                Issue.record("Expected unexpectedEndOfFile, got \(error)")
            }
        }
    }

    @Test func testParserEnforcesDecodedMessageLimit() {
        let data = Self.fitData(rawContent: Self.eventStreamContent(messageCount: 3))

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(
                data: data,
                isCancelled: { false },
                maximumDecodedMessageCount: 2
            )
        }
        if let error {
            if case FITError.corruptedData(let message) = error {
                #expect(message.contains("Decoded message count exceeds maximum"))
            } else {
                Issue.record("Expected decoded-message limit error, got \(error)")
            }
        }
    }

    @Test func testParserCooperativelyCancelsAtCheckpoint() {
        let data = Self.fitData(rawContent: Self.eventStreamContent(messageCount: 1_001))
        var cancellationChecks = 0

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: data, isCancelled: {
                cancellationChecks += 1
                return cancellationChecks == 2
            })
        }
        if let error {
            #expect(error is CancellationError)
        }
        #expect(cancellationChecks == 2)
    }

    @Test func testFITDecoderReturnsEmptyWhenGPSRecordsHaveNoTimestamps() throws {
        let records = [
            Self.record(timestamp: nil, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            Self.record(timestamp: nil, latDegrees: 37.7750, lonDegrees: -122.4195, distanceMeters: 20)
        ]

        let points = try FITDecoder.decode(decodedFile: FITDecodedFile(records: records))

        #expect(points.isEmpty)
    }

    @Test func testFITDecoderInterpolatesPartialTimestamps() throws {
        let records = [
            Self.record(timestamp: 1_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            Self.record(timestamp: nil, latDegrees: 37.7750, lonDegrees: -122.4195, distanceMeters: 20),
            Self.record(timestamp: 1_020, latDegrees: 37.7751, lonDegrees: -122.4196, distanceMeters: 40),
            Self.record(timestamp: nil, latDegrees: 37.7752, lonDegrees: -122.4197, distanceMeters: 60)
        ]

        let points = try FITDecoder.decode(decodedFile: FITDecodedFile(records: records))

        #expect(points.count == 4)
        #expect(abs(points[1].timestamp.timeIntervalSince(points[0].timestamp) - 10) <= 0.001)
        #expect(abs(points[2].timestamp.timeIntervalSince(points[1].timestamp) - 10) <= 0.001)
        #expect(abs(points[3].timestamp.timeIntervalSince(points[2].timestamp) - 1) <= 0.001)
    }

    private static func fitData(
        records: [(timestamp: UInt32, latDegrees: Double, lonDegrees: Double, distanceMeters: Double)],
        zeroHeaderCRC: Bool = false
    ) -> Data {
        var content = Data()
        writeDefinition(to: &content)
        for record in records {
            content.append(0x00)
            append(record.timestamp, to: &content)
            append(semicircles(record.latDegrees), to: &content)
            append(semicircles(record.lonDegrees), to: &content)
            append(UInt32(record.distanceMeters * 100), to: &content)
        }
        return fitData(rawContent: content, zeroHeaderCRC: zeroHeaderCRC)
    }

    private static func eventStreamContent(messageCount: Int) -> Data {
        var content = Data()
        content.append(0x40) // definition, local type 0
        content.append(0x00) // reserved
        content.append(0x00) // little-endian
        content.append(contentsOf: [0x15, 0x00]) // global msg 21 (event)
        content.append(1)
        writeField(0, size: 1, type: 0, to: &content) // event enum

        for _ in 0..<messageCount {
            content.append(0x00)
            content.append(0)
        }
        return content
    }

    private static func fitData(
        rawContent content: Data,
        zeroHeaderCRC: Bool = false
    ) -> Data {
        var data = Data()
        data.append(14)
        data.append(16)
        data.append(contentsOf: [0x40, 0x01])
        append(UInt32(content.count), to: &data)
        data.append(contentsOf: [0x2E, 0x46, 0x49, 0x54]) // ".FIT"
        // Placeholder header CRC — patched below unless it stays zero.
        data.append(contentsOf: [0x00, 0x00])
        if !zeroHeaderCRC {
            // Patch header CRC (covers bytes 0..<12)
            let headerCRC = FITTestCRC.crc16(over: data[0..<12])
            data[12] = UInt8(headerCRC & 0xFF)
            data[13] = UInt8(headerCRC >> 8)
        }
        data.append(content)
        // Compute and append file CRC
        let fileCRC = FITTestCRC.crc16(over: data)
        data.append(UInt8(fileCRC & 0xFF))
        data.append(UInt8(fileCRC >> 8))
        return data
    }

    private static func writeDefinition(to data: inout Data) {
        data.append(0x40)
        data.append(0x00)
        data.append(0x00)
        data.append(contentsOf: [0x14, 0x00])
        data.append(4)
        writeField(253, size: 4, type: 134, to: &data)
        writeField(0, size: 4, type: 133, to: &data)
        writeField(1, size: 4, type: 133, to: &data)
        writeField(5, size: 4, type: 134, to: &data)
    }

    private static func writeField(_ number: UInt8, size: UInt8, type: UInt8, to data: inout Data) {
        data.append(number)
        data.append(size)
        data.append(type)
    }

    private static func record(
        timestamp: UInt32?,
        latDegrees: Double,
        lonDegrees: Double,
        distanceMeters: Double
    ) -> FITRecordMessage {
        var record = FITRecordMessage()
        record.timestamp = timestamp
        record.positionLat = semicircles(latDegrees)
        record.positionLong = semicircles(lonDegrees)
        record.distance = UInt32(distanceMeters * 100)
        return record
    }

    private static func semicircles(_ degrees: Double) -> Int32 {
        Int32((degrees * pow(2, 31) / 180).rounded())
    }

    // MARK: - Compressed Timestamp Tests

    /// Garmin's FIT SDK does not read compressed-timestamp record headers,
    /// so a file that uses one is refused with its own error.
    @Test func testCompressedTimestampRecordIsRefused() {
        var content = Data()
        Self.writeDefinition(to: &content)
        content.append(0x00) // normal data message, local type 0
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)
        content.append(0x80 | 10) // compressed header: local type 0, offset 10
        Self.append(Self.semicircles(37.7750), to: &content)
        Self.append(Self.semicircles(-122.4195), to: &content)
        Self.append(UInt32(2000), to: &content)

        let error = #expect(throws: (any Error).self) {
            try FITParser.parse(data: Self.fitData(rawContent: content))
        }
        if let error {
            if case FITError.unsupportedCompressedTimestamp = error {} else {
                Issue.record("expected .unsupportedCompressedTimestamp, got \(error)")
            }
        }
    }

    // MARK: - Multi-Message Type Tests

    @Test func testFileIDMessageIsParsed() throws {
        var content = Data()

        // Definition for file_id (global 0): 3 fields
        content.append(0x40) // definition, local type 0
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x00, 0x00]) // global msg 0 (file_id)
        content.append(3)
        Self.writeField(0, size: 1, type: 2, to: &content)   // type (uint8)
        Self.writeField(1, size: 2, type: 132, to: &content)  // manufacturer (uint16)
        Self.writeField(4, size: 4, type: 134, to: &content)  // time_created (uint32)

        // Data message
        content.append(0x00)
        content.append(4) // type = activity
        let manufacturer: UInt16 = 1 // Garmin
        content.append(contentsOf: withUnsafeBytes(of: manufacturer.littleEndian) { Array($0) })
        let timeCreated: UInt32 = 1_000_000
        content.append(contentsOf: withUnsafeBytes(of: timeCreated.littleEndian) { Array($0) })

        // Also add a record definition + record so the file isn't empty
        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let data = Self.fitData(rawContent: content)
        let decoded = try FITParser.parse(data: data)

        #expect(decoded.fileID != nil)
        #expect(decoded.fileID?.type == 4)
        #expect(decoded.fileID?.manufacturer == 1)
        #expect(decoded.fileID?.timeCreated == timeCreated)
    }

    @Test func testSessionMessageIsParsed() throws {
        var content = Data()

        // Definition for session (global 18): key fields
        content.append(0x40) // definition, local type 0
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x12, 0x00]) // global msg 18 (session)
        content.append(4)
        Self.writeField(253, size: 4, type: 134, to: &content) // timestamp
        Self.writeField(5, size: 1, type: 2, to: &content)     // sport
        Self.writeField(6, size: 1, type: 2, to: &content)     // sub_sport
        Self.writeField(9, size: 4, type: 134, to: &content)   // total_distance

        // Session data
        content.append(0x00)
        Self.append(UInt32(1_000_100), to: &content) // timestamp
        content.append(1)  // sport = running
        content.append(0)  // sub_sport = generic
        Self.append(UInt32(500000), to: &content) // total_distance (5000m * 100)

        // Record definition + record
        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let data = Self.fitData(rawContent: content)
        let decoded = try FITParser.parse(data: data)

        #expect(decoded.sessions.count == 1)
        #expect(decoded.sessions[0].sport == 1) // running
        #expect(decoded.sessions[0].subSport == 0)
        #expect(decoded.sessions[0].totalDistance == 500000)
    }

    @Test func testEventMessageIsParsed() throws {
        var content = Data()

        // Definition for event (global 21)
        content.append(0x40)
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x15, 0x00]) // global msg 21 (event)
        content.append(4)
        Self.writeField(253, size: 4, type: 134, to: &content) // timestamp
        Self.writeField(0, size: 1, type: 2, to: &content)     // event
        Self.writeField(1, size: 1, type: 2, to: &content)     // event_type
        Self.writeField(2, size: 1, type: 2, to: &content)     // event_group

        // Timer start event
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        content.append(0)  // event = timer
        content.append(0)  // event_type = start
        content.append(0)  // event_group

        // Record definition + record
        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let data = Self.fitData(rawContent: content)
        let decoded = try FITParser.parse(data: data)

        #expect(decoded.events.count == 1)
        #expect(decoded.events[0].event == 0) // timer
        #expect(decoded.events[0].eventType == 0) // start
        #expect(decoded.events[0].timerEventType == .start)
    }

    @Test func testActivityMessageAndSourceOrderAreRetained() throws {
        var content = Data()

        content.append(0x40)
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x22, 0x00]) // global msg 34 (activity)
        content.append(4)
        Self.writeField(253, size: 4, type: 134, to: &content)
        Self.writeField(0, size: 4, type: 134, to: &content)
        // Profile activity fields: 1 num_sessions (uint16), 2 type (enum).
        Self.writeField(1, size: 2, type: 132, to: &content)
        Self.writeField(2, size: 1, type: 0, to: &content)

        content.append(0x00)
        Self.append(UInt32(1_000_100), to: &content)
        Self.append(UInt32(60_000), to: &content)
        let sessionCount: UInt16 = 1
        content.append(contentsOf: withUnsafeBytes(of: sessionCount.littleEndian) { Array($0) })
        content.append(0) // manual activity type

        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let decoded = try FITParser.parse(data: Self.fitData(rawContent: content))

        #expect(decoded.activities.count == 1)
        #expect(decoded.activities[0].timestamp == 1_000_100)
        #expect(decoded.activities[0].totalTimerTime == 60_000)
        #expect(decoded.activities[0].numSessions == 1)
        #expect(decoded.orderedMessages.count == 2)
        guard case .activity = decoded.orderedMessages[0],
              case .record = decoded.orderedMessages[1]
        else {
            Issue.record("Expected activity then record source order"); return
        }
    }

    @Test func testDeviceInfoMessageIsParsed() throws {
        var content = Data()

        // Definition for device_info (global 23), using official profile fields.
        content.append(0x40)
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x17, 0x00]) // global msg 23 (device_info)
        content.append(9)
        Self.writeField(253, size: 4, type: 134, to: &content) // timestamp
        Self.writeField(0, size: 1, type: 2, to: &content)     // device_index
        Self.writeField(1, size: 1, type: 2, to: &content)     // device_type
        Self.writeField(2, size: 2, type: 132, to: &content)   // manufacturer
        Self.writeField(3, size: 4, type: 140, to: &content)   // serial_number (uint32z)
        Self.writeField(4, size: 2, type: 132, to: &content)   // product
        Self.writeField(5, size: 2, type: 132, to: &content)   // software_version
        Self.writeField(6, size: 1, type: 2, to: &content)     // hardware_version
        Self.writeField(27, size: 10, type: 7, to: &content)   // product_name

        // Device info data
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        content.append(0) // device index
        content.append(1) // device type
        let manufacturer: UInt16 = 1 // Garmin
        content.append(contentsOf: withUnsafeBytes(of: manufacturer.littleEndian) { Array($0) })
        Self.append(UInt32(123_456), to: &content)
        let product: UInt16 = 3111
        content.append(contentsOf: withUnsafeBytes(of: product.littleEndian) { Array($0) })
        let softwareVersion: UInt16 = 123
        content.append(contentsOf: withUnsafeBytes(of: softwareVersion.littleEndian) { Array($0) })
        content.append(7) // hardware version
        content.append(contentsOf: Array("Forerunner".utf8))

        // Record
        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let data = Self.fitData(rawContent: content)
        let decoded = try FITParser.parse(data: data)

        #expect(decoded.deviceInfo.count == 1)
        #expect(decoded.deviceInfo[0].deviceIndex == 0)
        #expect(decoded.deviceInfo[0].deviceType == 1)
        #expect(decoded.deviceInfo[0].manufacturer == 1)
        #expect(decoded.deviceInfo[0].serialNumber == 123_456)
        #expect(decoded.deviceInfo[0].product == 3111)
        #expect(decoded.deviceInfo[0].softwareVersion == 123)
        #expect(decoded.deviceInfo[0].hardwareVersion == 7)
        #expect(decoded.deviceInfo[0].productName == "Forerunner")
    }

    /// `source_type` is field 25 (enum) in the official profile; with a local
    /// source, `device_type` holds `local_device_type`, where 4 is barometer.
    @Test func testDeviceInfoSourceTypeIsParsed() throws {
        var content = Data()
        content.append(0x40)
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x17, 0x00]) // global msg 23 (device_info)
        content.append(3)
        Self.writeField(0, size: 1, type: 2, to: &content)  // device_index
        Self.writeField(1, size: 1, type: 2, to: &content)  // device_type
        Self.writeField(25, size: 1, type: 0, to: &content) // source_type (enum)

        content.append(0x00)
        content.append(1)    // device index
        content.append(4)    // device type: barometer when local
        content.append(5)    // source type: local
        content.append(0x00)
        content.append(2)
        content.append(0xFF) // device type invalid
        content.append(0xFF) // source type invalid

        Self.writeDefinition(to: &content)
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)

        let decoded = try FITParser.parse(data: Self.fitData(rawContent: content))

        #expect(decoded.deviceInfo.count == 2)
        #expect(decoded.deviceInfo[0].deviceIndex == 1)
        #expect(decoded.deviceInfo[0].deviceType == 4)
        #expect(decoded.deviceInfo[0].sourceType == 5)
        #expect(decoded.deviceInfo[1].deviceType == nil, "0xFF is the uint8 invalid value")
        #expect(decoded.deviceInfo[1].sourceType == nil, "0xFF is the enum invalid value")
    }

    // MARK: - Enhanced Metrics Tests

    @Test func testEnhancedAltitudeAndSpeedAreParsed() throws {
        var content = Data()

        // Definition with enhanced altitude (field 78) and enhanced speed (field 73)
        content.append(0x40) // definition, local type 0
        content.append(0x00)
        content.append(0x00)
        content.append(contentsOf: [0x14, 0x00]) // global msg 20 (record)
        content.append(6)
        Self.writeField(253, size: 4, type: 134, to: &content) // timestamp (uint32)
        Self.writeField(0, size: 4, type: 133, to: &content)   // position_lat (sint32)
        Self.writeField(1, size: 4, type: 133, to: &content)   // position_long (sint32)
        Self.writeField(5, size: 4, type: 134, to: &content)   // distance (uint32)
        Self.writeField(78, size: 4, type: 134, to: &content)  // enhanced_altitude (uint32)
        Self.writeField(73, size: 4, type: 134, to: &content)  // enhanced_speed (uint32)

        // Values exceed UInt16 so this catches any accidental truncation of the
        // profile-defined UInt32 enhanced fields.
        content.append(0x00)
        Self.append(UInt32(1_000_000), to: &content)
        Self.append(Self.semicircles(37.7749), to: &content)
        Self.append(Self.semicircles(-122.4194), to: &content)
        Self.append(UInt32(0), to: &content)
        Self.append(UInt32(100_000), to: &content) // enhanced_altitude
        Self.append(UInt32(200_000), to: &content) // enhanced_speed

        let data = Self.fitData(rawContent: content)
        let decoded = try FITParser.parse(data: data)

        #expect(decoded.records.count == 1)
        #expect(decoded.records[0].enhancedAltitude == 100_000)
        #expect(decoded.records[0].enhancedSpeed == 200_000)

        // Verify enhanced altitude is retained as source data while the route
        // quality pipeline rejects an impossible device speed.
        let points = try FITDecoder.decode(decodedFile: decoded)
        #expect(points.count == 1)
        // enhanced altitude: (100000 / 5.0) - 500 = 19500.0
        #expect(abs((points[0].altitudeMeters ?? 0) - 19_500.0) <= 0.01)
        // enhanced speed decodes to 200m/s, which is not credible run data.
        #expect(points[0].speedMetersPerSecond == nil)
    }

    @Test func testInvalidEnhancedMetricFallsBackToLegacyValue() throws {
        var record = Self.record(
            timestamp: 1_000,
            latDegrees: 37.7749,
            lonDegrees: -122.4194,
            distanceMeters: 0
        )
        record.enhancedAltitude = FITParser.invalidUint32
        record.altitude = 2_550 // 10m
        record.enhancedSpeed = FITParser.invalidUint32
        record.speed = 3_500 // 3.5m/s

        let points = try FITDecoder.decode(decodedFile: FITDecodedFile(records: [record]))

        #expect(points[0].altitudeMeters == 10.0)
        #expect(points[0].speedMetersPerSecond == 3.5)
    }

    // MARK: - Session Selection Tests

    @Test func testSessionAssociationDerivesStartTimeFromElapsedDuration() throws {
        var decodedFile = FITDecodedFile()
        var session = FITSessionMessage()
        session.sport = FITSport.running.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        session.timestamp = 1_000_100
        session.totalElapsedTime = 100_000 // milliseconds
        decodedFile.sessions = [session]

        decodedFile.records = [
            Self.record(timestamp: 1_000_000, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            Self.record(timestamp: 1_000_100, latDegrees: 37.7750, lonDegrees: -122.4195, distanceMeters: 20),
            Self.record(timestamp: 1_000_101, latDegrees: 37.7751, lonDegrees: -122.4196, distanceMeters: 40)
        ]

        let points = try FITDecoder.decode(decodedFile: decodedFile)

        #expect(points.count == 2)
    }

    @Test func testSessionSelectionRejectsMultipleRunningSessions() throws {
        var decodedFile = FITDecodedFile()

        for _ in 0..<2 {
            var session = FITSessionMessage()
            session.sport = FITSport.running.rawValue
            session.startPositionLat = Self.semicircles(37.7749)
            session.startPositionLong = Self.semicircles(-122.4194)
            decodedFile.sessions.append(session)
        }

        decodedFile.records = [FITRecordMessage()]

        let error = #expect(throws: (any Error).self) {
            try FITDecoder.decode(decodedFile: decodedFile)
        }
        if let error {
            if case WorkoutImportError.parsingError(let message) = error {
                #expect(message.contains("2 runs"))
            } else {
                Issue.record("Expected parsingError, got \(error)")
            }
        }
    }

    @Test func testSessionSelectionAcceptsWheelchairPushRun() throws {
        var decodedFile = FITDecodedFile()

        var session = FITSessionMessage()
        session.sport = FITSport.wheelchairPushRun.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        session.startTime = 1_000_000
        session.timestamp = 1_000_100
        decodedFile.sessions = [session]

        for i in 0..<5 {
            decodedFile.records.append(Self.record(
                timestamp: UInt32(1_000_000 + i * 20),
                latDegrees: 37.7749 + Double(i) * 0.0001,
                lonDegrees: -122.4194 + Double(i) * 0.0001,
                distanceMeters: Double(i) * 10
            ))
        }

        let points = try FITDecoder.decode(decodedFile: decodedFile)
        #expect(points.count == 5)
    }

    @Test func testSessionSelectionRejectsWheelchairPushWalk() throws {
        var decodedFile = FITDecodedFile()

        var session = FITSessionMessage()
        session.sport = FITSport.wheelchairPushWalk.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        decodedFile.sessions = [session]

        let error = #expect(throws: (any Error).self) {
            try FITDecoder.decode(decodedFile: decodedFile)
        }
        if let error {
            if case WorkoutImportError.parsingError(let message) = error {
                #expect(message.contains("Wheelchair push walk"))
                #expect(message.contains("Only running workouts"))
            } else {
                Issue.record("Expected parsingError, got \(error)")
            }
        }
    }

    @Test func testSessionSelectionFallsBackWithoutSessions() throws {
        var decodedFile = FITDecodedFile()
        // No sessions — should fall back to legacy

        var record = FITRecordMessage()
        record.timestamp = 1_000_000
        record.positionLat = Self.semicircles(37.7749)
        record.positionLong = Self.semicircles(-122.4194)
        record.distance = 0
        decodedFile.records = [record]

        let points = try FITDecoder.decode(decodedFile: decodedFile)
        #expect(points.count == 1)
    }

    // MARK: - Timer Event Segmentation Tests

    @Test func testTimerEventSegmentationSplitsRoute() throws {
        var decodedFile = FITDecodedFile()

        // Running session
        var session = FITSessionMessage()
        session.sport = FITSport.running.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        session.startTime = 1_000_000
        session.timestamp = 1_000_120
        decodedFile.sessions = [session]

        // Timer start at t=1000000
        var event1 = FITEventMessage()
        event1.timestamp = 1_000_000
        event1.event = 0 // timer
        event1.eventType = 0 // start
        decodedFile.events.append(event1)

        // Timer stop at t=1000040
        var event2 = FITEventMessage()
        event2.timestamp = 1_000_040
        event2.event = 0 // timer
        event2.eventType = 1 // stop
        decodedFile.events.append(event2)

        // Timer start at t=1000080 (resume)
        var event3 = FITEventMessage()
        event3.timestamp = 1_000_080
        event3.event = 0 // timer
        event3.eventType = 0 // start
        decodedFile.events.append(event3)

        // 6 records spanning the full session
        for i in 0..<6 {
            var record = FITRecordMessage()
            record.timestamp = UInt32(1_000_000 + i * 20)
            record.positionLat = Self.semicircles(37.7749 + Double(i) * 0.0001)
            record.positionLong = Self.semicircles(-122.4194 + Double(i) * 0.0001)
            record.distance = UInt32(i * 1000)
            decodedFile.records.append(record)
        }

        let points = try FITDecoder.decode(decodedFile: decodedFile)
        // The record collected during the paused interval is excluded, and the
        // resumed route starts a new segment without a geographic distance jump.
        #expect(points.count == 5)
        #expect(points.map(\.routeSegmentIndex) == [0, 0, 0, 1, 1])
        #expect(
            abs(points[3].distanceFromStartMeters - points[2].distanceFromStartMeters) <= 0.001
        )

        var workout = RunWorkout(routePoints: points)
        WorkoutAnalyzer().analyze(&workout)
        #expect(abs(workout.summary.totalElapsedSeconds - 100) <= 0.001)
        #expect(abs(workout.summary.totalActiveSeconds - 60) <= 0.001)
        #expect(abs(workout.summary.totalPausedSeconds - 40) <= 0.001)
    }

    @Test func testSameTimestampResumeKeepsFollowingUntimestampedRecord() throws {
        let baseTimestamp: UInt32 = 1_000_000
        var decodedFile = FITDecodedFile()

        var session = FITSessionMessage()
        session.sport = FITSport.running.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        decodedFile.sessions = [session]
        decodedFile.records = [
            Self.record(timestamp: baseTimestamp, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            Self.record(timestamp: baseTimestamp + 1, latDegrees: 37.7750, lonDegrees: -122.4194, distanceMeters: 10),
            Self.record(timestamp: nil, latDegrees: 37.7751, lonDegrees: -122.4194, distanceMeters: 20),
            Self.record(timestamp: baseTimestamp + 2, latDegrees: 37.7752, lonDegrees: -122.4194, distanceMeters: 30)
        ]

        var start = FITEventMessage()
        start.timestamp = baseTimestamp
        start.event = 0
        start.eventType = FITTimerEventType.start.rawValue
        var stop = FITEventMessage()
        stop.timestamp = baseTimestamp + 1
        stop.event = 0
        stop.eventType = FITTimerEventType.stop.rawValue
        var resume = FITEventMessage()
        resume.timestamp = baseTimestamp + 1
        resume.event = 0
        resume.eventType = FITTimerEventType.start.rawValue
        decodedFile.events = [start, stop, resume]

        let points = try FITDecoder.decodeRaw(decodedFile: decodedFile)

        #expect(points.count == 4)
        #expect(points.map(\.routeSegmentIndex) == [0, 0, 1, 1])
    }

    @Test func testBetweenSamplesResumeDoesNotClaimAmbiguousUntimestampedRecord() throws {
        let baseTimestamp: UInt32 = 1_000_000
        var decodedFile = FITDecodedFile()

        var session = FITSessionMessage()
        session.sport = FITSport.running.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        decodedFile.sessions = [session]
        decodedFile.records = [
            Self.record(timestamp: baseTimestamp, latDegrees: 37.7749, lonDegrees: -122.4194, distanceMeters: 0),
            Self.record(timestamp: baseTimestamp + 5, latDegrees: 37.7750, lonDegrees: -122.4194, distanceMeters: 10),
            Self.record(timestamp: nil, latDegrees: 37.7751, lonDegrees: -122.4194, distanceMeters: 20),
            Self.record(timestamp: baseTimestamp + 10, latDegrees: 37.7752, lonDegrees: -122.4194, distanceMeters: 30)
        ]

        var start = FITEventMessage()
        start.timestamp = baseTimestamp
        start.event = 0
        start.eventType = FITTimerEventType.start.rawValue
        var stop = FITEventMessage()
        stop.timestamp = baseTimestamp + 7
        stop.event = 0
        stop.eventType = FITTimerEventType.stop.rawValue
        var resume = FITEventMessage()
        resume.timestamp = baseTimestamp + 7
        resume.event = 0
        resume.eventType = FITTimerEventType.start.rawValue
        decodedFile.events = [start, stop, resume]

        let points = try FITDecoder.decodeRaw(decodedFile: decodedFile)

        #expect(points.count == 3)
        #expect(points.map(\.routeSegmentIndex) == [0, 0, 1])
        #expect(points.last?.timestamp == FITParser.timestampToDate(baseTimestamp + 10))
    }

    @Test func testHundredThousandRecordsWithManyTimerSegmentsStayWithinLinearBudget() throws {
        let pointCount = 100_000
        let recordsPerCycle = 10
        let activeRecordsPerCycle = 5
        let baseTimestamp: UInt32 = 1_000_000
        var decodedFile = FITDecodedFile()

        var session = FITSessionMessage()
        session.sport = FITSport.running.rawValue
        session.startPositionLat = Self.semicircles(37.7749)
        session.startPositionLong = Self.semicircles(-122.4194)
        session.startTime = baseTimestamp
        session.timestamp = baseTimestamp + UInt32(pointCount - 1)
        decodedFile.sessions = [session]

        decodedFile.records.reserveCapacity(pointCount)
        for index in 0..<pointCount {
            decodedFile.records.append(Self.record(
                timestamp: baseTimestamp + UInt32(index),
                latDegrees: 37.7749 + (Double(index) * 0.000_000_1),
                lonDegrees: -122.4194,
                distanceMeters: Double(index)
            ))
        }

        let cycleCount = pointCount / recordsPerCycle
        decodedFile.events.reserveCapacity(cycleCount * 2)
        for cycle in 0..<cycleCount {
            let cycleStart = cycle * recordsPerCycle
            var start = FITEventMessage()
            start.timestamp = baseTimestamp + UInt32(cycleStart)
            start.event = 0
            start.eventType = FITTimerEventType.start.rawValue
            decodedFile.events.append(start)

            var stop = FITEventMessage()
            stop.timestamp = baseTimestamp + UInt32(cycleStart + activeRecordsPerCycle - 1)
            stop.event = 0
            stop.eventType = FITTimerEventType.stop.rawValue
            decodedFile.events.append(stop)
        }

        let clock = ContinuousClock()
        let began = clock.now
        let points = try FITDecoder.decodeRaw(decodedFile: decodedFile)
        let duration = began.duration(to: clock.now)

        #expect(points.count == cycleCount * activeRecordsPerCycle)
        #expect(points.prefix(activeRecordsPerCycle).map(\.routeSegmentIndex) == Array(repeating: 0, count: activeRecordsPerCycle))
        #expect(points[activeRecordsPerCycle].routeSegmentIndex == 1)
        #expect(points.last?.routeSegmentIndex == cycleCount - 1)
        #expect(duration < .seconds(20), "100,000-record FIT segmentation took \(duration)")
    }

    // MARK: - Ordered Messages Test

    private static func append(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }

    private static func append(_ value: Int32, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }
}
