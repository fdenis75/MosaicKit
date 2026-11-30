import CoreGraphics
import Metal
import Testing
@testable import MosaicKit

@Suite("Mosaic background")
struct MosaicBackgroundTests {

    @Test("Every initializer turns movie colors on by default (I-47)")
    func movieColorsDefaultOn() {
        #expect(MosaicConfiguration().useMovieColorsForBg)
        #expect(MosaicConfiguration(density: .m).useMovieColorsForBg)
        #expect(MosaicConfiguration(width: 2000).useMovieColorsForBg)
        #expect(MosaicConfiguration.default.useMovieColorsForBg)
    }

    @Test("The movie-color background is opaque up to its edges (I-48)")
    func backgroundIsOpaque() throws {
        let context = try #require(CGContext(
            data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let frame = try #require(context.makeImage())

        let texture = try #require(try MetalImageProcessor().processImagesToMTLTexture(
            images: [frame], maxColors: 5, outputSize: CGSize(width: 320, height: 180)))
        var pixels = [UInt8](repeating: 0, count: 320 * 180 * 4)
        texture.getBytes(&pixels, bytesPerRow: 320 * 4,
                         from: MTLRegionMake2D(0, 0, 320, 180), mipmapLevel: 0)

        let lowestAlpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }.min()
        #expect(lowestAlpha == 255)
    }
}
