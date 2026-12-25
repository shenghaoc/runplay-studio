import Foundation
import ImageIO
import RunPlayCore
import Testing
import UniformTypeIdentifiers
@testable import RunPlayStudio

/// The reader works on real image data: ImageIO writes the test photos with
/// EXIF and GPS metadata, and reads them back.
@Suite struct RunPhotoImageReaderTests {
    private static let gregorianUTC: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        Self.gregorianUTC.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))!
    }

    // MARK: - Metadata

    @Test func testCaptureTimeWithOffsetIsAnAbsoluteTime() throws {
        let data = try RunPhotoTestImages.data(
            dateTimeOriginal: "2026:07:05 15:31:20", offsetTimeOriginal: "+08:00"
        )

        let prepared = try #require(RunPhotoImageReader.prepare(data))

        #expect(prepared.metadata.captureTime == .absolute(utc(2026, 7, 5, 7, 31, 20)))
        #expect(prepared.metadata.coordinate == nil)
    }

    @Test func testCaptureTimeWithoutOffsetIsAClockReading() throws {
        let data = try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:31:20")

        let prepared = try #require(RunPhotoImageReader.prepare(data))

        #expect(prepared.metadata.captureTime == .wallClock(utc(2026, 7, 5, 15, 31, 20)))
    }

    @Test func testGPSPositionIsReadWithItsHemispheres() throws {
        let data = try RunPhotoTestImages.data(gps: .init(latitude: -33.8568, longitude: -70.6483))

        let coordinate = try #require(RunPhotoImageReader.prepare(data)?.metadata.coordinate)

        #expect(abs(coordinate.latitude - -33.8568) < 0.000_01)
        #expect(abs(coordinate.longitude - -70.6483) < 0.000_01)
    }

    /// A camera without an offset tag, but with a GPS fix 20 s before the
    /// photo: the fix gives the clock's zone, UTC+8.
    @Test func testTheGPSFixTimeGivesTheZoneOfTheClock() throws {
        let data = try RunPhotoTestImages.data(
            dateTimeOriginal: "2026:07:05 15:31:20",
            gps: .init(latitude: 1.3, longitude: 103.8, date: "2026:07:05", time: "07:31:00")
        )

        let prepared = try #require(RunPhotoImageReader.prepare(data))

        #expect(prepared.metadata.captureTime == .absolute(utc(2026, 7, 5, 7, 31, 20)))
    }

    @Test func testAnImageWithoutMetadataHasNone() throws {
        let prepared = try #require(RunPhotoImageReader.prepare(try RunPhotoTestImages.data()))

        #expect(prepared.metadata == RunPhotoMetadata())
    }

    @Test func testHEICPhotosAreRead() throws {
        let data = try RunPhotoTestImages.data(
            type: .heic,
            dateTimeOriginal: "2026:07:05 15:31:20",
            offsetTimeOriginal: "-03:30",
            gps: .init(latitude: 1.3, longitude: 103.8)
        )

        let prepared = try #require(RunPhotoImageReader.prepare(data))

        #expect(prepared.metadata.captureTime == .absolute(utc(2026, 7, 5, 19, 1, 20)))
        #expect(prepared.metadata.coordinate != nil)
    }

    @Test func testDataThatIsNotAnImageIsRefused() {
        #expect(RunPhotoImageReader.prepare(Data("not an image".utf8)) == nil)
        #expect(RunPhotoImageReader.prepare(Data()) == nil)
    }

    @Test func testOffsetsAreParsed() {
        #expect(RunPhotoImageReader.utcOffsetSeconds("+08:00") == 28_800)
        #expect(RunPhotoImageReader.utcOffsetSeconds("-03:30") == -12_600)
        #expect(RunPhotoImageReader.utcOffsetSeconds("+00:00") == 0)
        #expect(RunPhotoImageReader.utcOffsetSeconds("08:00") == nil)
        #expect(RunPhotoImageReader.utcOffsetSeconds("+25:00") == nil)
        #expect(RunPhotoImageReader.utcOffsetSeconds("") == nil)
    }

    @Test func testAnInvalidDateIsNoClockReading() {
        #expect(RunPhotoImageReader.clockReading(date: "2026:13:40", time: "10:00:00") == nil)
        #expect(RunPhotoImageReader.clockReading(date: "0000:00:00", time: "00:00:00") == nil)
        #expect(RunPhotoImageReader.clockReading(date: "2026:07:05", time: "07:31:20.50") == utc(2026, 7, 5, 7, 31, 20))
    }

    // MARK: - The library's copy

    /// The copy holds pixels only: no capture time, no GPS position.
    @Test func testTheStoredCopyHasNoMetadata() throws {
        let data = try RunPhotoTestImages.data(
            dateTimeOriginal: "2026:07:05 15:31:20",
            offsetTimeOriginal: "+08:00",
            gps: .init(latitude: 1.3, longitude: 103.8, date: "2026:07:05", time: "07:31:00")
        )
        // The test photo itself does have them.
        #expect(RunPhotoTestImages.properties(of: data)[kCGImagePropertyGPSDictionary] != nil)

        let stored = try #require(RunPhotoImageReader.prepare(data)).imageData
        let properties = RunPhotoTestImages.properties(of: stored)

        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil)
        #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] == nil)
        #expect(properties[kCGImagePropertyTIFFDictionary] == nil)
        #expect(RunPhotoImageReader.prepare(stored)?.metadata == RunPhotoMetadata())
    }

    @Test func testTheStoredCopyIsDownscaledAndKeepsItsShape() throws {
        let data = try RunPhotoTestImages.data(width: 4_096, height: 1_024)

        let stored = try #require(RunPhotoImageReader.prepare(data)).imageData
        let properties = RunPhotoTestImages.properties(of: stored)

        #expect(properties[kCGImagePropertyPixelWidth] as? Int == RunPhotoImageReader.storedMaxPixelSize)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 512)
        #expect(stored.count < data.count)
    }

    @Test func testASmallPhotoIsNotEnlarged() throws {
        let stored = try #require(RunPhotoImageReader.prepare(try RunPhotoTestImages.data(width: 400, height: 300))).imageData
        let properties = RunPhotoTestImages.properties(of: stored)

        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 400)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 300)
    }

    /// A photo stored sideways with an orientation tag is turned upright in
    /// the copy, which has no tag.
    @Test func testTheStoredCopyIsUpright() throws {
        // Pixels: red on the left. Orientation "right": shown, red is on top.
        let data = try RunPhotoTestImages.data(width: 400, height: 300, orientation: .right)

        let stored = try #require(RunPhotoImageReader.prepare(data)).imageData
        let properties = RunPhotoTestImages.properties(of: stored)

        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 300)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        let top = try #require(RunPhotoTestImages.pixel(of: stored, x: 150, y: 20))
        let bottom = try #require(RunPhotoTestImages.pixel(of: stored, x: 150, y: 380))
        #expect(top[0] > 200 && top[2] < 60)
        #expect(bottom[2] > 200 && bottom[0] < 60)
    }

    @Test func testTheOriginalDataIsNotChanged() throws {
        let data = try RunPhotoTestImages.data(dateTimeOriginal: "2026:07:05 15:31:20")
        let copy = Data(data)

        _ = RunPhotoImageReader.prepare(data)

        #expect(data == copy)
    }

    @Test func testAThumbnailOfTheStoredCopyIsSmall() throws {
        let stored = try #require(RunPhotoImageReader.prepare(try RunPhotoTestImages.data(width: 2_000, height: 1_000))).imageData

        let thumbnail = try #require(RunPhotoImageReader.thumbnail(fromStored: stored))

        #expect(thumbnail.width == RunPhotoImageReader.thumbnailMaxPixelSize)
        #expect(thumbnail.height == RunPhotoImageReader.thumbnailMaxPixelSize / 2)
    }
}
