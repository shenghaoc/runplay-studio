import XCTest

/// `FITImporter` is a RunPlayPlatform type and its tests are in
/// `RunPlayPlatformTests/FITImporterTests.swift`. What stays here is the pin on
/// this target's own FIT fixture writer, which
/// `AppStateFITSessionImportTests` builds its files with.
final class FITImporterTests: XCTestCase {

    /// `FITFixtureBuilder` is the third fixture writer that emits a FIT
    /// header, pinned here like the other two.
    ///
    /// FIT file-header layout (C SDK `example-sdk/fit.h:193-201`): a 12/14-byte
    /// header of `header_size`, `protocol_version`, `profile_version`,
    /// `data_size`, `data_type[4]` — bytes 8..<12 — and an optional header
    /// `crc`. The data-type bytes are the ASCII string ".FIT". Asserted as a
    /// literal, never through `FITParser.fitDataType`: the original header bug
    /// survived precisely because every fixture writer and the parser agreed
    /// on the same wrong spelling, so fixture-referencing tests passed while
    /// real files were rejected at the header.
    func testFixtureBuilderEmitsSpecifiedDataTypeBytes() {
        let specDataType: [UInt8] = [0x2E, 0x46, 0x49, 0x54] // ".", "F", "I", "T"
        // Every builder writes its header through the one `writeHeader`, so
        // one built container pins the writer.
        let data = FITFixtureBuilder.buildTwoRunningSessions()
        XCTAssertEqual(
            Array(data[8..<12]),
            specDataType,
            "buildTwoRunningSessions must carry \".FIT\" at header bytes 8..<12"
        )
        XCTAssertEqual(data[0], 14, "buildTwoRunningSessions header length")
    }
}
