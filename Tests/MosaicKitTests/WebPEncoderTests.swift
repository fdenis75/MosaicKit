import CoreGraphics
import Foundation
import ImageIO
import Testing
import MosaicKitWebP

/// The encoder must not depend on the pixel layout of the image it is given.
@Suite("WebP encoder")
struct WebPEncoderTests {
    /// Opaque layouts, including the BGRA one common to Metal and CoreGraphics on Apple hardware.
    static let layouts: [UInt32] = [
        CGImageAlphaInfo.premultipliedLast.rawValue,
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
    ]

    /// A solid red image. The odd width gives rows with padding.
    private func redImage(bitmapInfo: UInt32) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 33, height: 16, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: bitmapInfo))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 33, height: 16))
        return try #require(context.makeImage())
    }

    private func expectRed(_ data: Data, frames: Int) throws {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == frames)
        for index in 0..<CGImageSourceGetCount(source) {
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(image.width == 33 && image.height == 16)
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                                    bitsPerComponent: 8, bytesPerRow: 4,
                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            #expect(pixel[0] > 230 && pixel[1] < 30 && pixel[2] < 30, "decoded \(pixel)")
        }
    }

    @Test("Still WebP keeps colors for any pixel layout", arguments: layouts)
    func stillColors(bitmapInfo: UInt32) throws {
        let data = try DefaultMosaicKitWebPEncoder().encodeStillWebP(redImage(bitmapInfo: bitmapInfo), quality: 90)
        try expectRed(data, frames: 1)
    }

    @Test("Animated WebP keeps colors for any pixel layout", arguments: layouts)
    func animatedColors(bitmapInfo: UInt32) throws {
        let red = try redImage(bitmapInfo: bitmapInfo)
        // Identical frames would be merged, so the second one differs in one pixel.
        let context = try #require(CGContext(data: nil, width: 33, height: 16, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: bitmapInfo))
        context.draw(red, in: CGRect(x: 0, y: 0, width: 33, height: 16))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 32, y: 15, width: 1, height: 1))
        let marked = try #require(context.makeImage())
        let data = try DefaultMosaicKitWebPEncoder().encodeAnimatedWebP(frames: [red, marked], frameDelay: 0.1)
        try expectRed(data, frames: 2)
    }

    @Test("Still WebP keeps device RGB values and straight alpha")
    func valuesAndAlpha() throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let data = try DefaultMosaicKitWebPEncoder().encodeStillWebP(#require(context.makeImage()), quality: 100)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { buffer in
            let target = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                               bitsPerComponent: 8, bytesPerRow: 4,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            target.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        // Premultiplied (102, 51, 26, 128).
        for (value, expected) in zip(pixel, [102, 51, 26, 128]) {
            #expect(abs(Int(value) - expected) <= 8, "decoded \(pixel)")
        }
    }
}
