/// FIT CRC-16 for test fixtures that write raw FIT bytes. Production checks
/// CRCs with the SDK's `Decoder.checkIntegrity()`; the SDK's calculator
/// cannot be created outside it, so the fixtures compute their own.
public enum FITTestCRC {
    public static func crc16<S: Sequence>(over bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                crc = crc & 1 != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1
            }
        }
        return crc
    }
}
