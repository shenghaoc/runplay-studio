import Compression
import Foundation
import zlib

/// Two synthetic Apple Health exports in ZIP64 layouts that use a data
/// descriptor. ZIPFoundation 0.9.20 reads one of them and not the other, and the
/// one it cannot read is a layout that a ZIP writer may produce.
///
/// The bytes are laid out by hand because Info-ZIP cannot produce both features
/// together for content this small. `zip -fz` forces ZIP64 only when it can seek
/// back over its output. When the output is not seekable, it leaves the ZIP64
/// records out and still writes the `0xFFFFFFFF` directory-offset sentinel into
/// the 32-bit end record, which is malformed. Checked with Zip 3.0 (Apple's
/// build).
///
/// Each archive holds one deflated entry, `apple_health_export/export.xml`, with
/// an invented workout. Its local header sets general-purpose bit 3 and leaves
/// the CRC and both sizes zero; the data descriptor and the central directory
/// carry the real values. A ZIP64 end record and locator follow the directory.
enum Zip64DescriptorArchive {
    /// How the central directory gives the entry's local-header offset, which is
    /// 0 because the entry starts the file.
    enum OffsetLayout {
        /// In the 32-bit field. The ZIP64 extra field then holds only the sizes,
        /// because it carries a value only for a field that holds the sentinel.
        case in32BitField
        /// In the ZIP64 extra field, with the sentinel `0xFFFFFFFF` in the 32-bit
        /// field. A writer that follows the specification may choose this.
        case inExtraField
    }

    static let entryName = "apple_health_export/export.xml"

    static let document = Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <HealthData locale="en_US">
    <Record type="HKQuantityTypeIdentifierHeartRate" value="141" startDate="2026-09-01 08:30:00 +0000" endDate="2026-09-01 08:30:00 +0000"/>
    <Workout workoutActivityType="HKWorkoutActivityTypeRunning" startDate="2026-09-01 08:00:00 +0000" endDate="2026-09-01 09:00:00 +0000"/>
    </HealthData>

    """.utf8)

    private static let versionZip64: UInt16 = 45
    private static let dataDescriptorFlag: UInt16 = 0x0008
    private static let methodDeflate: UInt16 = 8
    private static let dosDate1980: UInt16 = 0x0021
    private static let sentinel: UInt32 = 0xFFFF_FFFF

    static func build(offset layout: OffsetLayout) throws -> Data {
        let compressed = try deflate(document)
        let name = Data(entryName.utf8)
        let checksum = UInt32(crc32(0, Array(document), uInt(document.count)))
        let uncompressedSize = UInt64(document.count)
        let compressedSize = UInt64(compressed.count)

        var archive = Data()
        archive.append(littleEndian: UInt32(0x0403_4B50))   // local file header
        archive.append(littleEndian: versionZip64)          // version needed
        archive.append(littleEndian: dataDescriptorFlag)
        archive.append(littleEndian: methodDeflate)
        archive.append(littleEndian: UInt16(0))             // time
        archive.append(littleEndian: dosDate1980)
        archive.append(littleEndian: UInt32(0))             // CRC-32, deferred
        archive.append(littleEndian: UInt32(0))             // compressed size, deferred
        archive.append(littleEndian: UInt32(0))             // uncompressed size, deferred
        archive.append(littleEndian: UInt16(name.count))
        archive.append(littleEndian: UInt16(0))             // extra length
        archive.append(name)
        archive.append(compressed)

        archive.append(littleEndian: UInt32(0x0807_4B50))   // data descriptor
        archive.append(littleEndian: checksum)
        archive.append(littleEndian: compressedSize)        // 8 bytes, as in ZIP64
        archive.append(littleEndian: uncompressedSize)

        var extra = Data()
        extra.append(littleEndian: UInt16(0x0001))          // ZIP64 extra field
        extra.append(littleEndian: UInt16(layout == .in32BitField ? 16 : 24))
        extra.append(littleEndian: uncompressedSize)
        extra.append(littleEndian: compressedSize)
        if layout == .inExtraField {
            extra.append(littleEndian: UInt64(0))           // local header offset
        }

        let directoryOffset = UInt64(archive.count)
        archive.append(littleEndian: UInt32(0x0201_4B50))   // central directory header
        archive.append(littleEndian: versionZip64)          // version made by
        archive.append(littleEndian: versionZip64)          // version needed
        archive.append(littleEndian: dataDescriptorFlag)
        archive.append(littleEndian: methodDeflate)
        archive.append(littleEndian: UInt16(0))             // time
        archive.append(littleEndian: dosDate1980)
        archive.append(littleEndian: checksum)
        archive.append(littleEndian: sentinel)              // compressed size, in the extra field
        archive.append(littleEndian: sentinel)              // uncompressed size, in the extra field
        archive.append(littleEndian: UInt16(name.count))
        archive.append(littleEndian: UInt16(extra.count))
        archive.append(littleEndian: UInt16(0))             // comment length
        archive.append(littleEndian: UInt16(0))             // disk number
        archive.append(littleEndian: UInt16(0))             // internal attributes
        archive.append(littleEndian: UInt32(0))             // external attributes
        archive.append(littleEndian: layout == .in32BitField ? 0 : sentinel)
        archive.append(name)
        archive.append(extra)
        let directorySize = UInt64(archive.count) - directoryOffset

        let zip64EndOffset = UInt64(archive.count)
        archive.append(littleEndian: UInt32(0x0606_4B50))   // ZIP64 end of central directory
        archive.append(littleEndian: UInt64(44))            // size of the rest of this record
        archive.append(littleEndian: versionZip64)
        archive.append(littleEndian: versionZip64)
        archive.append(littleEndian: UInt32(0))             // this disk
        archive.append(littleEndian: UInt32(0))             // directory disk
        archive.append(littleEndian: UInt64(1))             // entries on this disk
        archive.append(littleEndian: UInt64(1))             // entries
        archive.append(littleEndian: directorySize)
        archive.append(littleEndian: directoryOffset)

        archive.append(littleEndian: UInt32(0x0706_4B50))   // ZIP64 end locator
        archive.append(littleEndian: UInt32(0))             // disk of the ZIP64 end record
        archive.append(littleEndian: zip64EndOffset)
        archive.append(littleEndian: UInt32(1))             // disks

        archive.append(littleEndian: UInt32(0x0605_4B50))   // end of central directory
        archive.append(littleEndian: UInt16(0))             // this disk
        archive.append(littleEndian: UInt16(0))             // directory disk
        archive.append(littleEndian: UInt16(1))             // entries on this disk
        archive.append(littleEndian: UInt16(1))             // entries
        archive.append(littleEndian: UInt32(directorySize))
        archive.append(littleEndian: sentinel)              // directory offset, in the ZIP64 record
        archive.append(littleEndian: UInt16(0))             // comment length
        return archive
    }

    /// Compression's zlib algorithm writes a raw deflate stream, as ZIP needs.
    private static func deflate(_ data: Data) throws -> Data {
        var compressed = Data()
        let filter = try OutputFilter(.compress, using: .zlib) { chunk in
            if let chunk { compressed.append(chunk) }
        }
        try filter.write(data)
        try filter.finalize()
        return compressed
    }
}

private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
