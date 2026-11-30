import FountainCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a portrait looks like before it reaches `bible/` (FORMAT.md): any image the system can decode is
/// downscaled to a longest edge of `maxEdge` pixels (never enlarged, orientation applied) and re-encoded as
/// HEIC at `quality` (PNG when HEIC is not available), then shrunk again until the file fits the byte cap
/// (`CompanionStore.maxImageBytes`, 2 MB as in the Electron build). A phone photograph of several megabytes
/// thus becomes a few hundred kilobytes; the gallery shows it at a fraction of that.
public enum BiblePortrait {
    /// Longest edge kept, in pixels. Provisional: neither the plan nor FORMAT.md names one.
    public static let maxEdge = 2048
    public static let quality = 0.85
    /// The smallest edge the byte-cap loop tries before giving up.
    static let floorEdge = 256

    public enum Failure: Error, Equatable, Sendable {
        /// Not an image the system can decode.
        case unreadable
        /// Still above the cap at the smallest edge tried.
        case tooLarge
    }

    public struct Output: Sendable, Equatable {
        public var data: Data
        /// `heic` or `png`: both are accepted by `isBibleImageName`.
        public var ext: String
        public var width: Int
        public var height: Int
        public init(data: Data, ext: String, width: Int, height: Int) {
            self.data = data
            self.ext = ext
            self.width = width
            self.height = height
        }
    }

    /// Decodes `source` and returns the normalised file. Pure with respect to the file system.
    public static func normalise(
        _ source: Data, maxEdge: Int = BiblePortrait.maxEdge, byteCap: Int = CompanionStore.maxImageBytes
    ) throws -> Output {
        guard let image = CGImageSourceCreateWithData(source as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(image) > 0
        else { throw Failure.unreadable }
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        guard pixelWidth > 0, pixelHeight > 0 else { throw Failure.unreadable }

        var edge = max(1, min(maxEdge, max(pixelWidth, pixelHeight)))
        while true {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let scaled = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else { throw Failure.unreadable }
            let (data, ext) = encode(scaled)
            if let data, data.count <= byteCap {
                return Output(data: data, ext: ext, width: scaled.width, height: scaled.height)
            }
            if edge <= floorEdge { throw Failure.tooLarge }
            edge = max(floorEdge, edge * 3 / 4)
        }
    }

    private static func encode(_ image: CGImage) -> (Data?, String) {
        for (type, ext) in [(UTType.heic, "heic"), (UTType.png, "png")] {
            let out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), out.length > 0 { return (out as Data, ext) }
        }
        return (nil, "png")
    }
}
