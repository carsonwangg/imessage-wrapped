import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shrinks a contact photo to a small square-ish JPEG for the story's avatars and returns it
/// as a data: URL. Re-encoding also means the page only ever gets a fresh, plain JPEG made
/// here, never the original file.
enum PhotoEncoder {
    static let maxPixels = 160

    static func dataURL(_ data: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0,
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, thumb, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dst), out.length > 0 else { return nil }
        return "data:image/jpeg;base64," + (out as Data).base64EncodedString()
    }
}
