import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns any photo (HEIC, PNG, a 48-megapixel camera shot) into a JPEG no larger than `maxEdge` pixels on its
/// long edge, without decoding the full-size picture first. Re-encoding also drops the photo's metadata, such as
/// its GPS location, before it leaves the iPhone. Used by the share extension and the app's attach menu.
enum AdaPhotoShrinker {
    /// The long edge vision models work best at (the web app shrinks to the same size).
    static let chatEdge = 1568

    static func jpeg(from source: CGImageSource, maxEdge: Int = chatEdge, quality: Double = 0.85) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    static func jpeg(from data: Data, maxEdge: Int = chatEdge) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jpeg(from: source, maxEdge: maxEdge)
    }

    static func jpeg(contentsOf url: URL, maxEdge: Int = chatEdge) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return jpeg(from: source, maxEdge: maxEdge)
    }
}
