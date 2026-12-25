import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photo files for tests, written by ImageIO with real EXIF and GPS metadata.
enum RunPhotoTestImages {
    struct GPS {
        var latitude: Double
        var longitude: Double
        /// "2026:07:05" and "07:31:20", in UTC.
        var date: String?
        var time: String?
    }

    /// An image of `width` x `height` pixels with the given metadata.
    static func data(
        width: Int = 400,
        height: Int = 300,
        type: UTType = .jpeg,
        dateTimeOriginal: String? = nil,
        offsetTimeOriginal: String? = nil,
        gps: GPS? = nil,
        orientation: CGImagePropertyOrientation? = nil
    ) throws -> Data {
        let context = try makeContext(width: width, height: height)
        // The left half is red and the right half is blue, so a test can see
        // which way up a decoded copy is.
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        guard let image = context.makeImage() else { throw Failure.cannotDraw }

        var exif: [CFString: Any] = [:]
        if let dateTimeOriginal { exif[kCGImagePropertyExifDateTimeOriginal] = dateTimeOriginal }
        if let offsetTimeOriginal { exif[kCGImagePropertyExifOffsetTimeOriginal] = offsetTimeOriginal }
        var properties: [CFString: Any] = [:]
        if !exif.isEmpty { properties[kCGImagePropertyExifDictionary] = exif }
        if let gps {
            var values: [CFString: Any] = [
                kCGImagePropertyGPSLatitude: abs(gps.latitude),
                kCGImagePropertyGPSLatitudeRef: gps.latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(gps.longitude),
                kCGImagePropertyGPSLongitudeRef: gps.longitude < 0 ? "W" : "E",
            ]
            if let date = gps.date { values[kCGImagePropertyGPSDateStamp] = date }
            if let time = gps.time { values[kCGImagePropertyGPSTimeStamp] = time }
            properties[kCGImagePropertyGPSDictionary] = values
        }
        if let orientation { properties[kCGImagePropertyOrientation] = orientation.rawValue }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Failure.cannotEncode
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.cannotEncode }
        return data as Data
    }

    enum Failure: Error { case cannotDraw, cannotEncode }

    private static func makeContext(width: Int, height: Int) throws -> CGContext {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw Failure.cannotDraw }
        return context
    }

    /// The properties ImageIO reads from image data.
    static func properties(of data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    /// The red, green and blue of one pixel of image data, 0...255.
    static func pixel(of data: Data, x: Int, y: Int) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        // Draw the image so that pixel (x, y) from the top left lands at the origin.
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return [bytes[0], bytes[1], bytes[2]]
    }
}
