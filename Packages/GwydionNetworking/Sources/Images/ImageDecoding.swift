import CoreGraphics
import Foundation
import GwydionCore
import ImageIO

/// A decoded, downsampled bitmap. `CGImage` is immutable and safe to share across threads, which
/// is what makes the `@unchecked Sendable` sound. The UI turns it into a view with
/// `Image(decorative: image.cgImage, scale: displayScale)` (SwiftUI) — no UIKit/AppKit needed here.
public struct DecodedImage: @unchecked Sendable, Equatable {
    public let cgImage: CGImage
    public var pixelWidth: Int { cgImage.width }
    public var pixelHeight: Int { cgImage.height }
    /// Approximate memory held by the bitmap, used as the in-memory cache cost.
    public var byteCost: Int { cgImage.bytesPerRow * cgImage.height }

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
    }

    public static func == (lhs: DecodedImage, rhs: DecodedImage) -> Bool {
        lhs.cgImage === rhs.cgImage
    }
}

/// ImageIO-only decoding: no UIKit, AppKit or SwiftUI. Every function is pure and thread-safe.
public enum ImageDecoder {
    /// Decodes `data` and downsamples it so its longest edge is at most `maxPixelSize`, applying the
    /// EXIF orientation. Images are never upscaled. Refuses sources whose declared dimensions exceed
    /// `maxSourcePixels` (decompression-bomb guard) and anything ImageIO cannot decode (including
    /// SVG, which ImageIO does not render). Animated images decode to their first frame.
    public static func downsample(_ data: Data, maxPixelSize: Int, maxSourcePixels: Int = 64_000_000) throws -> DecodedImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard maxPixelSize > 0,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              CGImageSourceGetCount(source) > 0
        else {
            throw GwydionError.malformed(String(localized: "The image could not be decoded.", bundle: .module))
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else {
            throw GwydionError.malformed(String(localized: "The image could not be decoded.", bundle: .module))
        }
        guard width.multipliedReportingOverflow(by: height).partialValue <= maxSourcePixels,
              width <= 1_000_000, height <= 1_000_000
        else {
            throw GwydionError.unsupported(String(localized: "The image is too large to display (\(width) × \(height) pixels).", bundle: .module))
        }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height)),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
            throw GwydionError.malformed(String(localized: "The image could not be decoded.", bundle: .module))
        }
        return DecodedImage(cgImage: image)
    }

    /// Re-encodes a downsampled bitmap for the disk cache: PNG when it has transparency, otherwise
    /// JPEG at quality 0.85. `nil` if encoding fails (the image is then only cached in memory).
    public static func encodeForCache(_ image: DecodedImage) -> Data? {
        let alpha = image.cgImage.alphaInfo
        let hasAlpha = !(alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast)
        let type = (hasAlpha ? "public.png" : "public.jpeg") as CFString
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type, 1, nil) else { return nil }
        let options = hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image.cgImage, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
