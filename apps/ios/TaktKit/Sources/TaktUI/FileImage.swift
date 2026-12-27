import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photo bytes in and out of the files area.
public enum FileImage {
    /// Longest side of a kept photo: a ticket's small print and codes stay readable, at 1–2 MB a photo.
    public static let maxPixels = 2560

    public struct Prepared: Equatable, Sendable {
        public var jpeg: Data
        public var width: Int
        public var height: Int
    }

    /// `data` (HEIC, PNG, JPEG …) as an upright JPEG of at most `maxPixels`, without its metadata (the place it
    /// was taken, the camera). nil when it isn't an image.
    public static func prepare(_ data: Data) -> Prepared? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = scaled(source, maxPixels: maxPixels) else { return nil }
        return encode(image)
    }

    static func encode(_ image: CGImage) -> Prepared? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Prepared(jpeg: out as Data, width: image.width, height: image.height)
    }

    /// The photo in `file`, at most `maxPixels` on its longest side.
    static func load(_ file: URL, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { scaled($0, maxPixels: maxPixels) }
    }

    private static func scaled(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}
