import Foundation
import RunPlayCore

/// A minimal ZIP writer for synthetic fixtures: stored (uncompressed) entries
/// only. The Studio tests do not link ZIPFoundation, and a few stored entries
/// are all an archive import needs to read.
enum StoredZip {

    static func build(_ entries: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var directory = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let size = UInt32(entry.data.count)
            let checksum = crc32(entry.data)
            let offset = UInt32(archive.count)

            archive.append(littleEndian: UInt32(0x0403_4B50))   // local file header
            archive.append(littleEndian: UInt16(20))            // version needed
            archive.append(littleEndian: UInt16(0))             // flags
            archive.append(littleEndian: UInt16(0))             // method: stored
            archive.append(littleEndian: UInt16(0))             // time
            archive.append(littleEndian: UInt16(0x21))          // date
            archive.append(littleEndian: checksum)
            archive.append(littleEndian: size)                  // compressed
            archive.append(littleEndian: size)                  // uncompressed
            archive.append(littleEndian: UInt16(name.count))
            archive.append(littleEndian: UInt16(0))             // extra length
            archive.append(name)
            archive.append(entry.data)

            directory.append(littleEndian: UInt32(0x0201_4B50)) // central directory header
            directory.append(littleEndian: UInt16(20))          // version made by
            directory.append(littleEndian: UInt16(20))          // version needed
            directory.append(littleEndian: UInt16(0))           // flags
            directory.append(littleEndian: UInt16(0))           // method: stored
            directory.append(littleEndian: UInt16(0))           // time
            directory.append(littleEndian: UInt16(0x21))        // date
            directory.append(littleEndian: checksum)
            directory.append(littleEndian: size)                // compressed
            directory.append(littleEndian: size)                // uncompressed
            directory.append(littleEndian: UInt16(name.count))
            directory.append(littleEndian: UInt16(0))           // extra length
            directory.append(littleEndian: UInt16(0))           // comment length
            directory.append(littleEndian: UInt16(0))           // disk number
            directory.append(littleEndian: UInt16(0))           // internal attributes
            directory.append(littleEndian: UInt32(0))           // external attributes
            directory.append(littleEndian: offset)
            directory.append(name)
        }

        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        archive.append(littleEndian: UInt32(0x0605_4B50))       // end of central directory
        archive.append(littleEndian: UInt16(0))                 // this disk
        archive.append(littleEndian: UInt16(0))                 // directory disk
        archive.append(littleEndian: UInt16(entries.count))
        archive.append(littleEndian: UInt16(entries.count))
        archive.append(littleEndian: UInt32(directory.count))
        archive.append(littleEndian: directoryOffset)
        archive.append(littleEndian: UInt16(0))                 // comment length
        return archive
    }

    private static func crc32(_ data: Data) -> UInt32 {
        let table: [UInt32] = (0..<256).map { index in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
            }
            return value
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func append<Integer: FixedWidthInteger>(littleEndian value: Integer) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}
