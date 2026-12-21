import Compression
import Foundation
import ZIPFoundation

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
    case corruptDeflateData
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
        case .corruptDeflateData: return platformLocalized("GZIP data is corrupt or truncated")
        case .cancelled: return platformLocalized("GZIP decoding was cancelled")
        }
    }
}

/// Narrow GZIP decoder for Strava activity wrappers (`.fit.gz`, etc.).
///
/// Decodes every member of the file in turn and joins their output, as
/// RFC 1952 requires. Each member's header is validated (encryption and
/// unknown flags are refused), its raw deflate payload is inflated with the
/// Compression framework's `COMPRESSION_ZLIB` (raw deflate, without a gzip or
/// zlib wrapper), and its trailer's CRC32 and ISIZE are checked against that
/// member's output. Bytes after a member that are not another member are
/// refused. The joined output is capped, and cancellation is checked between
/// output chunks. One layer only: an inflated member is never decoded again.
struct GZIPDecoder: Sendable {

    var maxOutputBytes: Int
    var cancellationCheckStride: Int

    /// Output bytes produced per inflate step; cancellation is checked every
    /// `cancellationCheckStride` steps, counted over the whole file.
    private static let outputChunkBytes = 65_536

    init(
        maxOutputBytes: Int = Int(WorkoutArchiveSecurityPolicy.default.maxUncompressedEntryBytes),
        cancellationCheckStride: Int = WorkoutArchiveSecurityPolicy.default.cancellationCheckStride
    ) {
        self.maxOutputBytes = max(1, maxOutputBytes)
        self.cancellationCheckStride = max(1, cancellationCheckStride)
    }

    /// Decompress every GZIP member of `data` and join their output.
    func decode(
        _ data: Data,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Data {
        if isCancelled() { throw GZIPDecoderError.cancelled }
        let bytes = Data(data)
        guard bytes.count >= 18 else { throw GZIPDecoderError.truncatedHeader }

        var output = Data()
        // One step counter for the whole file, so a file of many small
        // members is checked for cancellation as often as one large member.
        var steps = 0
        try unsafe bytes.withUnsafeBytes { raw in
            // Every member is inflated from this one buffer; none is copied.
            let source = unsafe raw.assumingMemoryBound(to: UInt8.self)
            var memberStart = 0
            repeat {
                let payloadStart = try Self.payloadOffset(afterHeaderOf: bytes, memberStart: memberStart)
                let member = try unsafe inflateMember(
                    UnsafeBufferPointer(rebasing: source[payloadStart...]),
                    outputLimit: maxOutputBytes - output.count,
                    steps: &steps,
                    isCancelled: isCancelled
                )
                let trailerStart = payloadStart + member.consumedBytes
                guard trailerStart + 8 <= bytes.count else { throw GZIPDecoderError.truncatedData }
                if member.output.crc32(checksum: 0) != Self.uint32LE(bytes, at: trailerStart) {
                    throw GZIPDecoderError.crcMismatch
                }
                if UInt32(truncatingIfNeeded: member.output.count) != Self.uint32LE(bytes, at: trailerStart + 4) {
                    throw GZIPDecoderError.sizeMismatch
                }
                output.append(member.output)
                memberStart = trailerStart + 8
            } while memberStart < bytes.count
        }
        return output
    }

    private static func uint32LE(_ bytes: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { value, index in
            value | UInt32(bytes[offset + index]) << (8 * index)
        }
    }

    /// The offset just past the member header: the magic bytes, deflate as
    /// the method, only known flags, and the optional extra field, name,
    /// comment and header CRC those flags announce.
    private static func payloadOffset(afterHeaderOf bytes: Data, memberStart: Int) throws -> Int {
        var offset = memberStart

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
            while try readU8() != 0 {}
        }
        if flg & fcomment != 0 {
            while try readU8() != 0 {}
        }
        if flg & fhcrc != 0 {
            _ = try readU16LE()
        }
        return offset
    }

    /// Inflates the raw deflate stream at the start of `source` and
    /// reports how many input bytes it used, so the caller can find the
    /// member's trailer. Fails as soon as the output would pass
    /// `outputLimit`.
    ///
    /// The decoder takes every input byte it is handed, past the end of the
    /// stream too, so the end is found in two passes: the first feeds
    /// `searchPieceBytes` at a time and keeps the output, the second replays
    /// the input up to the piece where the first pass ended and then feeds
    /// that piece one byte at a time.
    private func inflateMember(
        _ source: UnsafeBufferPointer<UInt8>,
        outputLimit: Int,
        steps: inout Int,
        isCancelled: () -> Bool
    ) throws -> (output: Data, consumedBytes: Int) {
        guard !source.isEmpty else { throw GZIPDecoderError.corruptDeflateData }
        let search = try unsafe runDecoder(
            over: source, wholeBefore: 0, pieceBytes: Self.searchPieceBytes,
            outputLimit: outputLimit, steps: &steps, isCancelled: isCancelled
        )
        let exact = try unsafe runDecoder(
            over: source, wholeBefore: search.endPieceStart, pieceBytes: 1,
            outputLimit: outputLimit, steps: &steps, isCancelled: isCancelled
        )
        return (search.output, exact.endPieceStart + 1)
    }

    /// Input bytes per piece in the first pass of `inflateMember`.
    private static let searchPieceBytes = 512

    /// Runs one `COMPRESSION_ZLIB` decoder over `source`: everything before
    /// `wholeBefore` as one piece, then `pieceBytes` at a time, until the
    /// stream ends. Returns the output and where the last piece fed starts.
    ///
    /// Only the C `compression_stream` API shows how much input a stream
    /// took (`OutputFilter` hides it); its struct of raw buffer pointers is
    /// interop with no safe form, so every access here is `unsafe`.
    private func runDecoder(
        over source: UnsafeBufferPointer<UInt8>,
        wholeBefore: Int,
        pieceBytes: Int,
        outputLimit: Int,
        steps: inout Int,
        isCancelled: () -> Bool
    ) throws -> (output: Data, endPieceStart: Int) {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { unsafe stream.deallocate() }
        guard unsafe compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            == COMPRESSION_STATUS_OK else {
            throw GZIPDecoderError.corruptDeflateData
        }
        defer { unsafe _ = compression_stream_destroy(stream) }
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.outputChunkBytes)
        defer { unsafe chunk.deallocate() }

        var output = Data()
        var pieceStart = 0
        while pieceStart < source.count {
            let pieceEnd = pieceStart < wholeBefore ? wholeBefore : min(pieceStart + pieceBytes, source.count)
            unsafe stream.pointee.src_ptr = source.baseAddress! + pieceStart
            unsafe stream.pointee.src_size = pieceEnd - pieceStart
            var status = COMPRESSION_STATUS_OK
            var drained = false
            // Drain the piece: run until its input is taken and the output
            // buffer was not filled, or the stream ends.
            repeat {
                steps += 1
                if steps % cancellationCheckStride == 0, isCancelled() {
                    throw GZIPDecoderError.cancelled
                }
                let inputBefore = unsafe stream.pointee.src_size
                unsafe stream.pointee.dst_ptr = chunk
                unsafe stream.pointee.dst_size = Self.outputChunkBytes
                status = unsafe compression_stream_process(stream, 0)
                let inputLeft = unsafe stream.pointee.src_size
                let outputLeft = unsafe stream.pointee.dst_size
                let produced = Self.outputChunkBytes - outputLeft
                if Self.isCorrupt(status, produced: produced, inputBefore: inputBefore, inputLeft: inputLeft) {
                    throw GZIPDecoderError.corruptDeflateData
                }
                if output.count > outputLimit - produced { throw GZIPDecoderError.outputLimitExceeded }
                unsafe output.append(chunk, count: produced)
                drained = inputLeft == 0 && outputLeft > 0
            } while status == COMPRESSION_STATUS_OK && !drained
            if status == COMPRESSION_STATUS_END {
                return (output, pieceStart)
            }
            pieceStart = pieceEnd
        }
        // Every byte was fed and the stream did not end: it is truncated.
        throw GZIPDecoderError.corruptDeflateData
    }

    /// Whether one decoder step failed: an error, or no progress on input
    /// that is still waiting while the stream has not ended.
    private static func isCorrupt(
        _ status: compression_status, produced: Int, inputBefore: Int, inputLeft: Int
    ) -> Bool {
        if status == COMPRESSION_STATUS_ERROR { return true }
        let stalled = produced == 0 && inputBefore > 0 && inputLeft == inputBefore
        return status == COMPRESSION_STATUS_OK && stalled
    }
}
