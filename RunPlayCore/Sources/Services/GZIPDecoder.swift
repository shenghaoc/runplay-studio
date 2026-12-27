import Foundation
import zlib

/// Errors from the narrowly scoped GZIP envelope decoder.
enum GZIPDecoderError: Error, LocalizedError, Equatable, Sendable {
    case invalidMagic
    case outputLimitExceeded
    case corruptDeflateData
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidMagic: return coreLocalized("Not a GZIP stream")
        case .outputLimitExceeded: return coreLocalized("GZIP output exceeds size limit")
        case .corruptDeflateData: return coreLocalized("GZIP data is corrupt or truncated")
        case .cancelled: return coreLocalized("GZIP decoding was cancelled")
        }
    }
}

/// Narrow GZIP decoder for Strava activity wrappers (`.fit.gz`, etc.).
///
/// Decodes every member of the file in turn and joins their output, as
/// RFC 1952 requires. The system zlib reads each member: it validates the
/// header, inflates the payload and checks the trailer's CRC32 and ISIZE.
/// Bytes after a member that are not another member are refused. The joined
/// output is capped, and cancellation is checked between output chunks.
/// One layer only: an inflated member is never decoded again.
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
    ///
    /// zlib's `z_stream` is a C struct of raw buffer pointers: interop with
    /// no safe form, so every access here is `unsafe`.
    func decode(
        _ data: Data,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Data {
        if isCancelled() { throw GZIPDecoderError.cancelled }
        guard let inputBytes = uInt(exactly: data.count) else { throw GZIPDecoderError.corruptDeflateData }
        var stream = unsafe z_stream()
        // windowBits 15 + 16: the largest window, with the gzip wrapper.
        guard unsafe inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw GZIPDecoderError.corruptDeflateData
        }
        defer { unsafe _ = inflateEnd(&stream) }
        let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.outputChunkBytes)
        defer { unsafe chunk.deallocate() }

        var output = Data()
        // One step counter for the whole file, so a file of many small
        // members is checked for cancellation as often as one large member.
        var steps = 0
        try unsafe data.withUnsafeBytes { raw in
            // zlib does not write through `next_in`; its type is mutable only in C.
            unsafe stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            unsafe stream.avail_in = inputBytes
            repeat {
                guard unsafe stream.avail_in >= 2, unsafe stream.next_in[0] == 0x1f, unsafe stream.next_in[1] == 0x8b
                else { throw GZIPDecoderError.invalidMagic }
                guard unsafe inflateReset(&stream) == Z_OK else { throw GZIPDecoderError.corruptDeflateData }
                var status = Z_OK
                repeat {
                    steps += 1
                    if steps % cancellationCheckStride == 0, isCancelled() {
                        throw GZIPDecoderError.cancelled
                    }
                    unsafe stream.next_out = chunk
                    unsafe stream.avail_out = uInt(Self.outputChunkBytes)
                    status = unsafe inflate(&stream, Z_NO_FLUSH)
                    // A bad header, payload or trailer is `Z_DATA_ERROR`; input
                    // that ends inside a member is `Z_BUF_ERROR`.
                    guard status == Z_OK || status == Z_STREAM_END else {
                        throw GZIPDecoderError.corruptDeflateData
                    }
                    let produced = unsafe Self.outputChunkBytes - Int(stream.avail_out)
                    if produced > maxOutputBytes - output.count { throw GZIPDecoderError.outputLimitExceeded }
                    unsafe output.append(chunk, count: produced)
                } while status == Z_OK
            } while unsafe stream.avail_in > 0
        }
        return output
    }
}
