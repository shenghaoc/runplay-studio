import Foundation
import zlib
import RunPlayCore

/// Errors from the narrowly scoped GZIP envelope decoder.
enum GZIPDecoderError: Error, LocalizedError, Equatable, Sendable {
    case truncatedHeader
    case invalidMagic
    case unsupportedCompressionMethod
    case encryptedOrUnsupportedFlags
    case truncatedData
    case crcMismatch
    case sizeMismatch
    case outputLimitExceeded
    case inflateFailed(String)
    case concatenatedMembersNotSupported
    case cancelled

    var errorDescription: String? {
        switch self {
        case .truncatedHeader: return platformLocalized("GZIP header is truncated")
        case .invalidMagic: return platformLocalized("Not a GZIP stream")
        case .unsupportedCompressionMethod: return platformLocalized("Unsupported GZIP compression method")
        case .encryptedOrUnsupportedFlags: return platformLocalized("Encrypted or unsupported GZIP flags")
        case .truncatedData: return platformLocalized("GZIP stream is truncated")
        case .crcMismatch: return platformLocalized("GZIP CRC32 mismatch")
        case .sizeMismatch: return platformLocalized("GZIP uncompressed size mismatch")
        case .outputLimitExceeded: return platformLocalized("GZIP output exceeds size limit")
        case .inflateFailed(let detail): return platformLocalized("GZIP inflate failed: \(detail)")
        case .concatenatedMembersNotSupported: return platformLocalized("Concatenated GZIP members are not supported")
        case .cancelled: return platformLocalized("GZIP decoding was cancelled")
        }
    }
}

/// Narrow GZIP member decoder for Strava activity wrappers (`.fit.gz`, etc.).
///
/// Validates the header, rejects encryption/unsupported flags, inflates with
/// zlib, verifies CRC32 and ISIZE, enforces output limits, and supports
/// cooperative cancellation. Does not recursively decompress. Concatenated
/// members after the first are rejected.
struct GZIPDecoder: Sendable {

    var maxOutputBytes: Int
    var cancellationCheckStride: Int

    init(
        maxOutputBytes: Int = Int(WorkoutArchiveSecurityPolicy.default.maxUncompressedEntryBytes),
        cancellationCheckStride: Int = WorkoutArchiveSecurityPolicy.default.cancellationCheckStride
    ) {
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.cancellationCheckStride = max(1, cancellationCheckStride)
    }

    /// Decompress a single GZIP member.
    func decode(
        _ data: Data,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Data {
        if isCancelled() { throw GZIPDecoderError.cancelled }
        guard data.count >= 18 else { throw GZIPDecoderError.truncatedHeader }

        let bytes = [UInt8](data)
        let offset = try Self.payloadOffset(afterHeaderOf: bytes)

        // Trailer is last 8 bytes of the member. Compressed payload is between
        // header end and trailer. For a single member, trailer is end of data.
        guard bytes.count >= offset + 8 else { throw GZIPDecoderError.truncatedData }
        let trailerIndex = bytes.count - 8
        guard offset <= trailerIndex else { throw GZIPDecoderError.truncatedData }

        let compressed = Array(bytes[offset..<trailerIndex])
        let output = try inflateRaw(
            compressed,
            maxOutput: maxOutputBytes,
            isCancelled: isCancelled
        )

        let crcExpected = UInt32(bytes[trailerIndex])
            | (UInt32(bytes[trailerIndex + 1]) << 8)
            | (UInt32(bytes[trailerIndex + 2]) << 16)
            | (UInt32(bytes[trailerIndex + 3]) << 24)
        let isize = UInt32(bytes[trailerIndex + 4])
            | (UInt32(bytes[trailerIndex + 5]) << 8)
            | (UInt32(bytes[trailerIndex + 6]) << 16)
            | (UInt32(bytes[trailerIndex + 7]) << 24)

        // zlib's crc32 is a C function that reads through a raw byte pointer.
        let crcActual: UInt32 = unsafe output.withUnsafeBytes { buf in
            guard let p = unsafe buf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return UInt32(unsafe crc32(0, p, uInt(output.count)))
        }
        if crcActual != crcExpected {
            throw GZIPDecoderError.crcMismatch
        }
        if UInt32(truncatingIfNeeded: output.count) != isize {
            throw GZIPDecoderError.sizeMismatch
        }

        // Single-member policy: trailer must be the end of the buffer.
        // (We always use end-of-data as trailer; concatenated members would
        // mean the inflate stream ends earlier with leftover compressed bytes
        // that are not a valid single-member layout. Detect via inflate
        // not consuming all compressed input.)
        // inflateRaw already requires full consumption.

        return output
    }

    /// The offset just past the member header: the magic bytes, deflate as
    /// the method, only known flags, and the optional extra field, name,
    /// comment and header CRC those flags announce.
    private static func payloadOffset(afterHeaderOf bytes: [UInt8]) throws -> Int {
        var offset = 0

        func need(_ n: Int) throws {
            if offset + n > bytes.count { throw GZIPDecoderError.truncatedHeader }
        }
        func readU8() throws -> UInt8 {
            try need(1)
            let v = bytes[offset]
            offset += 1
            return v
        }
        func readU16LE() throws -> UInt16 {
            try need(2)
            let v = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            offset += 2
            return v
        }

        let id1 = try readU8()
        let id2 = try readU8()
        guard id1 == 0x1f, id2 == 0x8b else { throw GZIPDecoderError.invalidMagic }

        let cm = try readU8()
        guard cm == 8 else { throw GZIPDecoderError.unsupportedCompressionMethod }

        let flg = try readU8()
        // MTIME(4) + XFL(1) + OS(1)
        try need(6)
        offset += 6

        let fhcrc: UInt8 = 0x02
        let fextra: UInt8 = 0x04
        let fname: UInt8 = 0x08
        let fcomment: UInt8 = 0x10
        let ftext: UInt8 = 0x01
        let allowed = ftext | fhcrc | fextra | fname | fcomment
        if flg & ~allowed != 0 {
            throw GZIPDecoderError.encryptedOrUnsupportedFlags
        }

        if flg & fextra != 0 {
            let xlen = Int(try readU16LE())
            try need(xlen)
            offset += xlen
        }
        if flg & fname != 0 {
            while true {
                let b = try readU8()
                if b == 0 { break }
            }
        }
        if flg & fcomment != 0 {
            while true {
                let b = try readU8()
                if b == 0 { break }
            }
        }
        if flg & fhcrc != 0 {
            _ = try readU16LE()
        }
        return offset
    }

    private func inflateRaw(
        _ compressed: [UInt8],
        maxOutput: Int,
        isCancelled: () -> Bool
    ) throws -> Data {
        if compressed.isEmpty {
            throw GZIPDecoderError.truncatedData
        }

        // zlib's z_stream is a C struct of raw buffer pointers that inflate reads
        // and advances; every access to it below is C interop with no safe form.
        var stream = unsafe z_stream()
        var status = unsafe inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            throw GZIPDecoderError.inflateFailed("inflateInit2 (\(status))")
        }
        defer { unsafe inflateEnd(&stream) }

        return try compressed.withUnsafeBufferPointer { inBuf in
            unsafe stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.baseAddress!)
            unsafe stream.avail_in = uInt(inBuf.count)

            var output = Data()
            output.reserveCapacity(min(maxOutput, max(inBuf.count * 2, 4096)))
            let chunkSize = 65_536
            var chunk = [UInt8](repeating: 0, count: chunkSize)
            var iterations = 0

            while true {
                iterations += 1
                if iterations % max(1, cancellationCheckStride) == 0, isCancelled() {
                    throw GZIPDecoderError.cancelled
                }

                var hitOutputLimit = false
                var produced = 0
                status = chunk.withUnsafeMutableBufferPointer { outBuf in
                    unsafe stream.next_out = outBuf.baseAddress!
                    unsafe stream.avail_out = uInt(chunkSize)
                    let s = unsafe inflate(&stream, Z_NO_FLUSH)
                    produced = chunkSize - Int(unsafe stream.avail_out)
                    return s
                }
                if produced > 0 {
                    if output.count > maxOutput - produced {
                        hitOutputLimit = true
                    } else {
                        output.append(contentsOf: chunk[..<produced])
                    }
                }

                if hitOutputLimit || output.count > maxOutput {
                    throw GZIPDecoderError.outputLimitExceeded
                }

                let availableIn = unsafe stream.avail_in
                let availableOut = unsafe stream.avail_out
                if try Self.isStreamEnd(status, availableIn: availableIn, availableOut: availableOut, chunkSize: chunkSize) {
                    return output
                }
            }
        }
    }

    /// Whether one inflate call ended the single member. Input left after the
    /// end is a concatenated member; no progress, or a buffer error with no
    /// input left, is truncated data; any other status is an inflate failure.
    private static func isStreamEnd(
        _ status: Int32,
        availableIn: uInt,
        availableOut: uInt,
        chunkSize: Int
    ) throws -> Bool {
        switch status {
        case Z_STREAM_END:
            if availableIn != 0 {
                throw GZIPDecoderError.concatenatedMembersNotSupported
            }
            return true
        case Z_OK:
            if availableOut == uInt(chunkSize), availableIn == 0 {
                // No progress.
                throw GZIPDecoderError.truncatedData
            }
            return false
        case Z_BUF_ERROR:
            if availableIn == 0 {
                throw GZIPDecoderError.truncatedData
            }
            return false
        default:
            throw GZIPDecoderError.inflateFailed("inflate status \(status)")
        }
    }
}
