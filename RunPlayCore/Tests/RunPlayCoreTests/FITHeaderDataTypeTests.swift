import Foundation
@testable import RunPlayCore
import RunPlayFITTestSupport
import Testing

/// The FIT file header's data-type field, pinned against the specification
/// rather than against this repo's own fixtures.
///
/// Why this suite exists: the parser previously expected `"FIT "` (F, I, T,
/// space) while every real FIT file carries `".FIT"` (period, F, I, T). Every
/// fixture builder in the test suite wrote the same wrong bytes, so the whole
/// suite passed while the app could not import a single real FIT file. The
/// bug was invisible precisely because production and fixtures agreed with
/// each other and nothing checked either against the spec.
///
/// These assertions therefore use literal bytes taken from the specification
/// and from a real device file, never `FITParser.fitDataType` or a fixture
/// builder — a test written in terms of the thing under test would have
/// passed before the fix too. Because the parser is pinned here, a fixture
/// that drifts from the spec fails every fixture-based test.
@Suite struct FITHeaderDataTypeTests {

    /// The four bytes as the official SDKs spell them:
    ///  - C SDK   `example-sdk/fit.h:199` — `FIT_UINT8 data_type[4]; // ".FIT"`
    ///  - C++ SDK `src/fit_encode.cpp:118` —
    ///    `memcpy( ( FIT_UINT8 * )&file_header.data_type, ".FIT", 4 );`
    private let specDataType: [UInt8] = [0x2E, 0x46, 0x49, 0x54]

    /// A header built from real-file bytes must parse. These 12 bytes are the
    /// header of a Garmin-produced activity file: header size 12, protocol
    /// 0x10, profile 0x01FF, then the data-type field.
    @Test func testRealDeviceHeaderShapeParses() throws {
        var data = Data([0x0C, 0x10, 0xFF, 0x01])
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // data size 0
        data.append(contentsOf: specDataType)
        // A zero-length body still needs its trailing file CRC.
        let crc = FITTestCRC.crc16(over: data[0..<12])
        data.append(UInt8(crc & 0xFF))
        data.append(UInt8((crc >> 8) & 0xFF))

        #expect(throws: Never.self) {
            try FITParser.validateHeaderAndCRC(data: data)
        }
    }

    /// And a header carrying the old wrong spelling must be refused, so a
    /// regression shows up as a rejection rather than as silent acceptance.
    @Test func testHeaderWithTransposedSpellingIsRefused() {
        var data = Data([0x0C, 0x10, 0xFF, 0x01])
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        data.append(contentsOf: [0x46, 0x49, 0x54, 0x20]) // "FIT "
        let crc = FITTestCRC.crc16(over: data[0..<12])
        data.append(UInt8(crc & 0xFF))
        data.append(UInt8((crc >> 8) & 0xFF))

        let error = #expect(throws: (any Error).self) {
            try FITParser.validateHeaderAndCRC(data: data)
        }
        if let error {
            if case FITError.invalidDataType = error {} else {
                Issue.record("expected .invalidDataType, got \(error)")
            }
        }
    }
}
