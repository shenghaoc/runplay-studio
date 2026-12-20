import Foundation
import Testing
import zlib
@testable import RunPlayCore

@Suite struct GZIPDecoderTests {

    private func gzip(_ payload: Data) -> Data {
        // Build a minimal GZIP member using zlib compress with gzip wrapper.
        // Use compress2 is zlib format; build manually via deflateInit2 with windowBits 15+16.
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        precondition(initStatus == Z_OK)
        defer { deflateEnd(&stream) }

        var output = Data(count: payload.count + 64)
        return payload.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: UInt8.self).baseAddress!)
            stream.avail_in = uInt(payload.count)
            return output.withUnsafeMutableBytes { outBuf in
                stream.next_out = outBuf.bindMemory(to: UInt8.self).baseAddress!
                stream.avail_out = uInt(outBuf.count)
                let status = deflate(&stream, Z_FINISH)
                precondition(status == Z_STREAM_END)
                let written = outBuf.count - Int(stream.avail_out)
                return Data(outBuf.bindMemory(to: UInt8.self).prefix(written))
            }
        }
    }

    @Test func testValidRoundTrip() throws {
        let original = Data("hello fit-like payload for gzip tests".utf8)
        let compressed = gzip(original)
        let decoded = try GZIPDecoder().decode(compressed)
        #expect(decoded == original)
    }

    @Test func testInvalidMagic() {
        // 18 bytes pass the minimum-length guard, so the magic check decides.
        let data = Data(repeating: 0x00, count: 18)
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .invalidMagic)
        }
    }

    @Test func testTruncatedHeader() {
        let data = Data([0x1f, 0x8b, 0x08])
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .truncatedHeader)
        }
    }

    @Test func testUnsupportedCompressionMethod() {
        // ID1 ID2 CM=0 FLG MTIME XFL OS + fake trailer
        var data = Data([0x1f, 0x8b, 0x00, 0x00])
        data.append(contentsOf: [0,0,0,0, 0, 0])
        data.append(contentsOf: [0,0,0,0, 0,0,0,0])
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .unsupportedCompressionMethod)
        }
    }

    @Test func testOutputLimit() {
        let original = Data(repeating: 0x41, count: 2000)
        let compressed = gzip(original)
        let decoder = GZIPDecoder(maxOutputBytes: 100)
        let error = #expect(throws: (any Error).self) {
            try decoder.decode(compressed)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .outputLimitExceeded)
        }
    }

    @Test func testCRCMismatch() throws {
        var compressed = gzip(Data("abc".utf8))
        // Flip a trailer CRC byte
        compressed[compressed.count - 5] ^= 0xFF
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(compressed)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .crcMismatch)
        }
    }

    @Test func testTruncatedDeflateStreamIsRejected() {
        let compressed = gzip(Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
        // Drop the middle of the deflate payload but keep a full trailer.
        var truncated = compressed.prefix(compressed.count / 2)
        truncated.append(compressed.suffix(8))
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(truncated)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .corruptDeflateData)
        }
    }

    /// `printf a | gzip; printf b | gzip`: RFC 1952 joins the members.
    @Test func testConcatenatedMembersAreJoined() throws {
        let twoMembers = gzip(Data("a".utf8)) + gzip(Data("b".utf8))
        #expect(try GZIPDecoder().decode(twoMembers) == Data("ab".utf8))
        let identical = gzip(Data("a".utf8)) + gzip(Data("a".utf8))
        #expect(try GZIPDecoder().decode(identical) == Data("aa".utf8))
    }

    /// A first member that spans many input pieces and output chunks still
    /// ends exactly where its trailer starts.
    @Test func testLargeFirstMemberEndsAtItsTrailer() throws {
        let first = Data((0..<300_000).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })
        let second = Data("tail".utf8)
        #expect(try GZIPDecoder().decode(gzip(first) + gzip(second)) == first + second)
    }

    @Test func testTruncatedSecondMemberIsRejected() {
        let second = gzip(Data("b".utf8))
        let data = gzip(Data("a".utf8)) + second.prefix(second.count - 4)
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .truncatedData)
        }
    }

    @Test func testSecondMemberIsCheckedAgainstItsOwnTrailer() {
        var data = gzip(Data("a".utf8)) + gzip(Data("b".utf8))
        data[data.count - 5] ^= 0xFF
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .crcMismatch)
        }
    }

    @Test func testTrailingGarbageAfterAMemberIsRejected() {
        let data = gzip(Data("a".utf8)) + Data([0x00, 0x01, 0x02])
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder().decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .invalidMagic)
        }
    }

    @Test func testOutputLimitCoversEveryMember() {
        let data = gzip(Data(repeating: 0x41, count: 60)) + gzip(Data(repeating: 0x42, count: 60))
        let error = #expect(throws: (any Error).self) {
            try GZIPDecoder(maxOutputBytes: 100).decode(data)
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .outputLimitExceeded)
        }
    }

    @Test func testCancellation() {
        let original = Data(repeating: 0x42, count: 50_000)
        let compressed = gzip(original)
        let decoder = GZIPDecoder(cancellationCheckStride: 1)
        let error = #expect(throws: (any Error).self) {
            try decoder.decode(compressed, isCancelled: { true })
        }
        if let error {
            #expect((error as? GZIPDecoderError) == .cancelled)
        }
    }

    /// Cancellation is counted over the whole file: no single member here
    /// takes as many inflate steps as the stride.
    @Test func testCancellationIsCheckedAcrossManySmallMembers() throws {
        let member = gzip(Data("a".utf8))
        let data = (0..<200).reduce(into: Data()) { joined, _ in joined.append(member) }
        let decoder = GZIPDecoder(cancellationCheckStride: 64)
        #expect(try decoder.decode(data, isCancelled: { false }).count == 200)
        var checks = 0
        #expect(throws: GZIPDecoderError.cancelled) {
            try decoder.decode(data, isCancelled: {
                checks += 1
                return checks > 1
            })
        }
    }
}
