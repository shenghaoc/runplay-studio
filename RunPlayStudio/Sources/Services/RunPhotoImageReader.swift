import CoreGraphics
import Foundation
import ImageIO
import RunPlayCore
import UniformTypeIdentifiers

/// Reads a photo with ImageIO: its capture time and GPS position, the copy
/// the library keeps, and map thumbnails.
///
/// The original data is only read. The library's copy is drawn again from the
/// pixels, so it carries none of the original's metadata.
nonisolated enum RunPhotoImageReader {
    /// The longer side of the library's copy, in pixels.
    static let storedMaxPixelSize = 2_048
    /// The longer side of a map marker's image, in pixels (for a 2x screen).
    static let thumbnailMaxPixelSize = 96
    static let storedCompressionQuality = 0.8

    /// What the library needs of one photo.
    struct Prepared: Sendable {
        let metadata: RunPhotoMetadata
        /// The downscaled JPEG without metadata.
        let imageData: Data
    }

    /// Reads a photo from its original data, or returns nil when ImageIO
    /// cannot read the data as an image.
    static func prepare(_ data: Data) -> Prepared? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let imageData = downscaledJPEG(from: source)
        else { return nil }
        return Prepared(metadata: metadata(of: source), imageData: imageData)
    }

    // MARK: - Metadata

    static func metadata(of source: CGImageSource) -> RunPhotoMetadata {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return RunPhotoMetadata()
        }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        return RunPhotoMetadata(coordinate: coordinate(in: gps), captureTime: captureTime(exif: exif, gps: gps))
    }

    private static func coordinate(in gps: [CFString: Any]) -> RunPhotoMetadata.Coordinate? {
        guard let latitude = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              let longitude = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue,
              let latitudeRef = gps[kCGImagePropertyGPSLatitudeRef] as? String,
              let longitudeRef = gps[kCGImagePropertyGPSLongitudeRef] as? String
        else { return nil }
        let signedLatitude = latitudeRef.uppercased() == "S" ? -abs(latitude) : abs(latitude)
        let signedLongitude = longitudeRef.uppercased() == "W" ? -abs(longitude) : abs(longitude)
        guard (-90...90).contains(signedLatitude), (-180...180).contains(signedLongitude),
              signedLatitude != 0 || signedLongitude != 0
        else { return nil }
        return RunPhotoMetadata.Coordinate(latitude: signedLatitude, longitude: signedLongitude)
    }

    private static func captureTime(exif: [CFString: Any], gps: [CFString: Any]) -> RunPhotoCaptureTime? {
        guard let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
              let reading = clockReading(date: text.prefix(10), time: text.dropFirst(11))
        else { return nil }
        let offset = (exif[kCGImagePropertyExifOffsetTimeOriginal] as? String).flatMap(utcOffsetSeconds)
        var gpsDate: Date?
        if let date = gps[kCGImagePropertyGPSDateStamp] as? String,
           let time = gps[kCGImagePropertyGPSTimeStamp] as? String {
            gpsDate = clockReading(date: Substring(date), time: Substring(time))
        }
        return .from(wallClock: reading, utcOffsetSeconds: offset, gpsDate: gpsDate)
    }

    /// The date that an EXIF date ("2026:07:05") and time ("15:31:20") would
    /// be at UTC+0. Fractions of a second are dropped.
    static func clockReading(date: Substring, time: Substring) -> Date? {
        let dateParts = date.split(separator: ":").compactMap { Int($0) }
        let timeParts = time.split(separator: ":").compactMap { Int($0.prefix { $0.isNumber }) }
        guard dateParts.count == 3, timeParts.count == 3, dateParts[0] > 0 else { return nil }
        var components = DateComponents()
        components.year = dateParts[0]
        components.month = dateParts[1]
        components.day = dateParts[2]
        components.hour = timeParts[0]
        components.minute = timeParts[1]
        components.second = timeParts[2]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    /// The seconds of an EXIF UTC offset such as "+08:00" or "-03:30".
    static func utcOffsetSeconds(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let parts = trimmed.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...14).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        let seconds = parts[0] * 3_600 + parts[1] * 60
        return sign == "-" ? -seconds : seconds
    }

    // MARK: - Images

    /// The library's copy: upright, at most `storedMaxPixelSize` on its longer
    /// side, as a JPEG that holds pixels only.
    static func downscaledJPEG(from source: CGImageSource) -> Data? {
        guard let image = thumbnail(from: source, maxPixelSize: storedMaxPixelSize) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: storedCompressionQuality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// A small image of the library's copy for a map marker.
    static func thumbnail(fromStored data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(from: source, maxPixelSize: thumbnailMaxPixelSize)
    }

    private static func thumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Turns the pixels upright, so the copy needs no orientation tag.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
