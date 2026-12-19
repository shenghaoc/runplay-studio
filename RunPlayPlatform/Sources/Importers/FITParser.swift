import FITSwiftSDK
import Foundation
import RunPlayCore

/// Errors that can occur during FIT parsing.
enum FITError: Error, LocalizedError, Sendable {
    case emptyFile
    case invalidHeader
    case unsupportedProtocol(UInt8)
    case invalidDataType
    case unexpectedEndOfFile
    case missingDefinition(UInt8)
    case noRecordMessages
    case noGPSCoordinates
    case invalidCoordinates
    case corruptedData(String)
    case headerCRCMismatch
    case fileCRCMismatch
    case unsupportedCompressedTimestamp

    public var errorDescription: String? {
        // #lizard forgives(cyclomatic_complexity): an exhaustive mapping from
        // each FIT parse error to its localized description.
        switch self {
        case .emptyFile: return platformLocalized("FIT file is empty")
        case .invalidHeader: return platformLocalized("Invalid FIT file header")
        case .unsupportedProtocol(let v): return platformLocalized("Unsupported FIT protocol version: \(v)")
        case .invalidDataType: return platformLocalized("Invalid FIT data type (expected '.FIT')")
        case .unexpectedEndOfFile: return platformLocalized("Unexpected end of FIT file")
        case .missingDefinition(let t): return platformLocalized("Missing definition for message type \(t)")
        case .noRecordMessages: return platformLocalized("No record messages found in FIT file")
        case .noGPSCoordinates: return platformLocalized("No GPS coordinates found in FIT file")
        case .invalidCoordinates: return platformLocalized("Invalid coordinates in FIT file")
        case .corruptedData(let d): return platformLocalized("Corrupted FIT data: \(d)")
        case .headerCRCMismatch: return platformLocalized("FIT file appears to be corrupted. Try re-exporting it from your device.")
        case .fileCRCMismatch: return platformLocalized("FIT file appears to be corrupted. Try re-exporting it from your device.")
        case .unsupportedCompressedTimestamp: return platformLocalized("Compressed timestamp headers are not supported for this definition")
        }
    }
}

/// Reads FIT files with Garmin's FIT SDK and maps the messages this app uses
/// into `FITDecodedFile`.
///
/// The SDK decodes the records. This type checks the file header, the CRCs
/// and the resource limits first, and stops the decode on cancellation. The
/// SDK does not read compressed-timestamp record headers
/// (`Decoder.decodeCompressedTimestampDataMessage` always throws), so a file
/// that uses them is refused.
public struct FITParser {

    public init() {}

    /// Bytes 8..<12 of every FIT file. The FIT specification spells this
    /// ".FIT" — period first — not "FIT " with a trailing space.
    static let fitDataType: [UInt8] = [0x2E, 0x46, 0x49, 0x54] // ".FIT"
    static let fitEpoch: TimeInterval = 631065600 // 1989-12-31 00:00:00 UTC

    // Invalid values of the FIT base types the importer reads.
    static let invalidCoordinate: Int32 = 0x7FFFFFFF
    static let invalidUint16: UInt16 = 0xFFFF
    static let invalidUint32: UInt32 = 0xFFFFFFFF
    static let invalidUint8: UInt8 = 0xFF

    // Resource limits
    /// Derived from the shared product limit so no format restates the value.
    static let maxFileSize: Int = WorkoutImportResourceLimits.maxSourceFileBytes
    static let maxDefinitions: Int = 256
    static let maxDeveloperFieldCount: Int = 64
    static let maxDecodedMessageCount: Int = 1_000_000
    /// Bounded capacity of the retained field-description table.
    static let maxFieldDescriptions: Int = 256
    /// Upper bound on captured record developer field values per file.
    /// A realistic 1 Hz five-hour run carries roughly 10^5 values.
    static let maxRetainedDeveloperFieldValues: Int = 2_000_000

    /// Checkpoint interval for cancellation checks (every N messages).
    static let cancellationCheckInterval: Int = 1000

    // MARK: - Public API

    /// Parse FIT binary data and return a decoded file with all message types.
    public static func parse(
        data: Data,
        isCancelled: @escaping () -> Bool = { false }
    ) throws -> FITDecodedFile {
        try parse(
            data: data,
            isCancelled: isCancelled,
            maximumDecodedMessageCount: maxDecodedMessageCount
        )
    }

    /// Internal entry point with a configurable limit so resource protection
    /// remains directly testable without constructing a huge fixture.
    static func parse(
        data: Data,
        isCancelled: @escaping () -> Bool,
        maximumDecodedMessageCount: Int
    ) throws -> FITDecodedFile {
        guard maximumDecodedMessageCount > 0 else {
            throw FITError.corruptedData("Maximum decoded message count must be positive")
        }
        guard !data.isEmpty else {
            throw FITError.emptyFile
        }
        guard data.count <= maxFileSize else {
            throw FITError.corruptedData(platformLocalized("FIT file exceeds maximum size of \(maxFileSize / (1024 * 1024)) MB"))
        }
        try validateHeaderAndCRC(data: data)
        if isCancelled() {
            throw CancellationError()
        }

        let collector = FITMessageCollector(
            isCancelled: isCancelled,
            maximumDecodedMessageCount: maximumDecodedMessageCount
        )
        let decoder = Decoder(stream: InputStream(data: data))
        decoder.addMesgDefinitionListener(collector)
        decoder.addMesgListener(collector)
        do {
            try decoder.read()
        } catch let error as FITError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch Decoder.DecoderError.unexpectedCompressedTimestampHeaderFound {
            throw FITError.unsupportedCompressedTimestamp
        } catch Decoder.DecoderError.messageDefinitionNotFound(let localMesgNum) {
            throw FITError.missingDefinition(localMesgNum.rawValue)
        } catch {
            // The SDK's stream, definition and field errors are internal
            // types; their case name is the only detail it exposes.
            throw FITError.corruptedData(String(describing: error))
        }
        var decodedFile = collector.decodedFile
        decodedFile.droppedDeveloperFieldValueCount = collector.droppedDeveloperFieldValueCount
        return decodedFile
    }

    // MARK: - Header and CRC

    /// Check the header, the size and both CRCs before the SDK decodes.
    /// The SDK's own check returns only a Bool and accepts chained files;
    /// this one names the failure and refuses bytes after the CRC.
    static func validateHeaderAndCRC(data: Data) throws {
        guard data.count >= 12 else {
            throw FITError.invalidHeader
        }
        let headerLength = Int(data[data.startIndex])
        guard headerLength == 14 || headerLength == 12 else {
            throw FITError.invalidHeader
        }
        let protocolVersion = data[data.startIndex + 1]
        guard protocolVersion <= 32 else {
            throw FITError.unsupportedProtocol(protocolVersion)
        }
        let bytes = [UInt8](data)
        guard Array(bytes[8..<12]) == fitDataType else {
            throw FITError.invalidDataType
        }
        // A 14-byte header carries a CRC; 0x0000 means it was not computed.
        if headerLength == 14 {
            guard bytes.count >= 14 else {
                throw FITError.invalidHeader
            }
            let expectedCRC = littleEndianUInt16(bytes, at: 12)
            guard expectedCRC == 0 || expectedCRC == crc16(over: bytes[0..<12]) else {
                throw FITError.headerCRCMismatch
            }
        }
        let dataSize = Int(littleEndianUInt32(bytes, at: 4))
        let dataEnd = headerLength + dataSize
        guard bytes.count >= dataEnd + 2 else {
            throw FITError.unexpectedEndOfFile
        }
        guard bytes.count == dataEnd + 2 else {
            throw FITError.corruptedData(platformLocalized("FIT file contains trailing bytes after its CRC"))
        }
        guard littleEndianUInt16(bytes, at: dataEnd) == crc16(over: bytes[0..<dataEnd]) else {
            throw FITError.fileCRCMismatch
        }
    }

    private static func littleEndianUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func littleEndianUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(littleEndianUInt16(bytes, at: offset))
            | UInt32(littleEndianUInt16(bytes, at: offset + 2)) << 16
    }

    // MARK: - CRC-16 (FIT SDK)

    /// CRC-16 lookup table for FIT SDK polynomial 0x8005 (reflected: 0xA001).
    private static let crc16Table: [UInt16] = (0..<256).map { index in
        var crc = UInt16(index)
        for _ in 0..<8 {
            crc = crc & 1 != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
        }
        return crc
    }

    /// Compute CRC-16 over a byte sequence using the FIT SDK algorithm.
    /// The SDK's own `CrcCalculator.calculateCRC` is internal.
    public static func crc16<S: Sequence>(over bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc = (crc >> 8) ^ crc16Table[Int(crc ^ UInt16(byte)) & 0xFF]
        }
        return crc
    }
}

// MARK: - FIT Scaling and Conversion

extension FITParser {

    /// Return a FIT timestamp only when it is not the profile's invalid-value
    /// sentinel. Keeping this conversion central prevents raw optional values
    /// from being mistaken for real dates during session association.
    static func timestampIfValid(_ timestamp: UInt32?) -> UInt32? {
        guard let timestamp, timestamp != invalidUint32 else { return nil }
        return timestamp
    }

    /// Convert semicircle coordinates to degrees.
    public static func semicirclesToDegrees(_ semicircles: Int32) -> Double {
        Double(semicircles) * (180.0 / pow(2.0, 31))
    }

    /// Convert FIT timestamp to Date.
    public static func timestampToDate(_ timestamp: UInt32) -> Date {
        Date(timeIntervalSince1970: fitEpoch + Double(timestamp))
    }

    /// Convert scaled altitude to meters.
    public static func scaledAltitudeToMeters(_ scaled: UInt16) -> Double {
        (Double(scaled) / 5.0) - 500.0
    }

    /// Convert enhanced altitude (UInt32) to meters.
    /// Enhanced altitude uses scale 5, offset 500, but stored as UInt32.
    public static func enhancedAltitudeToMeters(_ scaled: UInt32) -> Double {
        (Double(scaled) / 5.0) - 500.0
    }

    /// Convert scaled distance to meters.
    public static func scaledDistanceToMeters(_ scaled: UInt32) -> Double {
        Double(scaled) / 100.0
    }

    /// Convert scaled speed to m/s.
    public static func scaledSpeedToMPS(_ scaled: UInt16) -> Double {
        Double(scaled) / 1000.0
    }

    /// Convert enhanced speed (UInt32) to m/s.
    /// Enhanced speed uses scale 1000, same as legacy.
    public static func enhancedSpeedToMPS(_ scaled: UInt32) -> Double {
        Double(scaled) / 1000.0
    }

    // Native running-dynamics record fields, scaled per the official Garmin
    // FIT SDK Profile 21.214.0. Every binding agrees on the field numbers,
    // base types, scales, offsets (all zero), and units; all are `uint16`
    // with invalid sentinel 0xFFFF:
    //
    //   field 39 vertical_oscillation  scale 10   unit mm
    //     C++    src/fit_profile.cpp:1079
    //     Swift  Sources/FITSwiftSDK/Profile/Mesgs/RecordMesg.swift:1158
    //   field 41 stance_time           scale 10   unit ms
    //     C++    src/fit_profile.cpp:1081
    //     Swift  RecordMesg.swift:1160
    //   field 83 vertical_ratio        scale 100  unit percent
    //     C++    src/fit_profile.cpp:1111
    //     Swift  RecordMesg.swift:1190
    //   field 84 stance_time_balance   scale 100  unit percent
    //     C++    src/fit_profile.cpp:1112
    //     Swift  RecordMesg.swift:1191
    //   field 85 step_length           scale 10   unit mm
    //     C++    src/fit_profile.cpp:1113
    //     Swift  RecordMesg.swift:1192
    //
    // (Field 40, stance_time_percent, has no RoutePoint home and is decoded
    // no further than the raw record field.) The getters' documented units —
    // `fit_record_mesg.hpp:943-947` mm, `:1009-1013` ms, `:2053-2057`
    // percent, `:2086-2090` percent, `:2119-2123` mm — and the Objective-C
    // bindings (`FITRecordMesg.h:121-132, 253-264`, all `FITFloat32`)
    // match the same table.

    /// Convert native vertical oscillation (field 39) to millimetres.
    public static func nativeVerticalOscillationToMillimeters(_ scaled: UInt16) -> Double {
        Double(scaled) / 10.0
    }

    /// Convert native stance time / ground contact time (field 41) to
    /// milliseconds.
    public static func nativeStanceTimeToMilliseconds(_ scaled: UInt16) -> Double {
        Double(scaled) / 10.0
    }

    /// Convert native vertical ratio (field 83) to percent.
    public static func nativeVerticalRatioToPercent(_ scaled: UInt16) -> Double {
        Double(scaled) / 100.0
    }

    /// Convert native stance time balance (field 84) to percent.
    public static func nativeStanceTimeBalanceToPercent(_ scaled: UInt16) -> Double {
        Double(scaled) / 100.0
    }

    /// Convert native step length (field 85) from millimetres to metres.
    public static func nativeStepLengthToMeters(_ scaled: UInt16) -> Double {
        (Double(scaled) / 10.0) / 1000.0
    }
}
