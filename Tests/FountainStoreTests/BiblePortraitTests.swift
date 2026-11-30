import CoreGraphics
import FountainCore
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FountainStore

/// Step 7: what reaches `bible/`: shrunk, re-encoded, under the cap, accepted by the format's own name rule.
@Suite struct BiblePortraitTests {
    /// A gradient with noise, as a PNG (a photograph-like source that does not compress to nothing).
    static func source(width: Int, height: Int, type: UTType = .png) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        var seed: UInt64 = 12345
        let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let noise = UInt8(truncatingIfNeeded: seed >> 56) & 0x3f
                let i = (y * width + x) * 4
                pixels[i] = UInt8(x * 255 / max(width, 1)) &+ noise
                pixels[i + 1] = UInt8(y * 255 / max(height, 1)) &+ noise
                pixels[i + 2] = noise &* 3
                pixels[i + 3] = 255
            }
        }
        let image = try #require(context.makeImage())
        let out = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func size(_ data: Data) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil),
            let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
            let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }

    @Test func aLargePhotographIsShrunkToTheMaxEdgeAndFitsTheCap() throws {
        let big = try Self.source(width: 3_600, height: 2_400)
        #expect(big.count > 2_000_000, "the source is heavier than the cap")
        let out = try BiblePortrait.normalise(big)
        #expect(max(out.width, out.height) == BiblePortrait.maxEdge)
        #expect(out.height == 1_365 || out.height == 1_366 || out.height == 1_364, "the aspect ratio is kept: \(out.width)x\(out.height)")
        #expect(out.data.count <= CompanionStore.maxImageBytes)
        #expect(Self.size(out.data).map { $0 == (out.width, out.height) } == true, "the bytes decode to what is reported")
        #expect(bibleImageExtensions.contains(out.ext))
        #expect(isBibleImageName(bibleImageName(id: "bib-x", ext: out.ext), id: "bib-x"))
    }

    @Test func aSmallImageIsNeverEnlarged() throws {
        let out = try BiblePortrait.normalise(try Self.source(width: 300, height: 200))
        #expect(out.width == 300 && out.height == 200)
    }

    @Test func aTightByteCapShrinksTheEdgeFurther() throws {
        let big = try Self.source(width: 1_600, height: 1_200)
        let loose = try BiblePortrait.normalise(big, byteCap: 10_000_000)
        let cap = loose.data.count / 3
        let tight = try BiblePortrait.normalise(big, byteCap: cap)
        #expect(tight.data.count <= cap)
        #expect(max(tight.width, tight.height) < max(loose.width, loose.height))
    }

    @Test func anImpossibleCapFailsInsteadOfWritingAnOversizedFile() throws {
        #expect(throws: BiblePortrait.Failure.tooLarge) { try BiblePortrait.normalise(try Self.source(width: 600, height: 400), byteCap: 10) }
    }

    @Test func somethingThatIsNotAnImageIsRefused() {
        #expect(throws: BiblePortrait.Failure.unreadable) { try BiblePortrait.normalise(Data("hello".utf8)) }
        #expect(throws: BiblePortrait.Failure.unreadable) { try BiblePortrait.normalise(Data()) }
    }

    @Test func aJPEGSourceIsAccepted() throws {
        let out = try BiblePortrait.normalise(try Self.source(width: 800, height: 600, type: .jpeg))
        #expect(out.width == 800)
    }
}
