import CoreGraphics
import Foundation
import simd
import Testing
@testable import MosaicKit

/// The movie-color background: which frames count, which colors are kept, and the mesh.
struct MosaicPaletteTests {

    private let black = SIMD3<UInt8>(0, 0, 0), white = SIMD3<UInt8>(255, 255, 255)
    private let blue = SIMD3<UInt8>(40, 90, 200), sand = SIMD3<UInt8>(170, 130, 100)

    private func px(_ color: SIMD3<UInt8>, _ count: Int) -> [SIMD3<UInt8>] {
        Array(repeating: color, count: count)
    }

    private func near(_ a: SIMD3<Float>, _ c: SIMD3<UInt8>) -> Bool {
        simd_distance(a * 255, SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z))) < 6
    }

    @Test("Only tiles between 25% and 75% count; all of them when none or no duration")
    func window() {
        #expect(MosaicPalette.windowIndices(times: [5, 24, 25, 50, 75, 76], duration: 100) == [2, 3, 4])
        #expect(MosaicPalette.windowIndices(times: [5, 95], duration: 100) == [0, 1])
        #expect(MosaicPalette.windowIndices(times: [1, 2], duration: nil) == [0, 1])
    }

    @Test("Very dark and very light tones are dropped when they do not dominate")
    func extremesDropped() {
        let colors = MosaicPalette.dominantColors(from: px(black, 40) + px(white, 30) + px(blue, 20) + px(sand, 10))
        #expect(colors.count == 5)
        #expect(near(colors.first ?? [-1, -1, -1], blue))
        #expect(colors.allSatisfy { near($0, blue) || near($0, sand) })
    }

    @Test("A dark tone covering more than half is kept")
    func dominantExtremeKept() {
        #expect(near(MosaicPalette.dominantColors(from: px(black, 60) + px(blue, 40)).first ?? [-1, -1, -1], black))
    }

    @Test("Half black, half white keeps both")
    func allExtremesKept() {
        let colors = MosaicPalette.dominantColors(from: px(black, 50) + px(white, 50))
        #expect(colors.contains { near($0, black) } && colors.contains { near($0, white) })
    }

    @Test("Dark tones that dominate together are kept, however they cluster")
    func splitDarkTonesKept() {
        let night = SIMD3<UInt8>(30, 30, 30)
        let colors = MosaicPalette.dominantColors(from: px(black, 40) + px(night, 30) + px(blue, 30))
        #expect(colors.contains { near($0, black) } && colors.contains { near($0, night) })
    }

    @Test("A few mid tones do not turn a black and white movie into them")
    func traceOfMidTonesDoesNotWin() {
        let gray = SIMD3<UInt8>(128, 128, 128)
        let colors = MosaicPalette.dominantColors(from: px(black, 49) + px(white, 49) + px(gray, 2))
        #expect(colors.contains { near($0, black) } && colors.contains { near($0, white) })
    }

    @Test("A single color is repeated; no pixels give no colors")
    func singleColorAndEmpty() {
        let colors = MosaicPalette.dominantColors(from: px(blue, 100))
        #expect(colors.count == 5 && colors.allSatisfy { near($0, blue) })
        #expect(MosaicPalette.dominantColors(from: []).isEmpty)
    }

    @Test("Gray is a color like any other")
    func grayKept() {
        let gray = SIMD3<UInt8>(120, 120, 120)
        #expect(near(MosaicPalette.dominantColors(from: px(gray, 100)).first ?? [-1, -1, -1], gray))
    }

    @Test("The mesh puts the largest color off center, is opaque and repeatable")
    func meshCenterIsLargestColorAndOpaque() throws {
        let colors: [SIMD3<Float>] = [[0.8, 0.2, 0.2], [0.2, 0.8, 0.2], [0.2, 0.2, 0.8], [0.8, 0.8, 0.2], [0.2, 0.8, 0.8]]
        let image = try #require(MosaicPalette.meshImage(colors: colors, side: 101))
        let data = try #require(image.dataProvider?.data as Data?)
        func at(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let o = y * image.bytesPerRow + x * 4
            return SIMD3(Float(data[o]), Float(data[o + 1]), Float(data[o + 2])) / 255
        }
        #expect(simd_distance(at(45, 55), colors[0]) < 0.05)
        #expect(stride(from: 3, to: data.count, by: 4).allSatisfy { data[$0] == 255 })
        let again = MosaicPalette.meshImage(colors: colors, side: 101)?.dataProvider?.data as Data?
        #expect(data == again)
    }

    @Test("Header text is light over dark backgrounds and dark over light ones")
    func textColor() {
        let tint = SIMD4<Float>(0.1, 0.1, 0.1, 0.25)
        #expect(MosaicPalette.prefersLightText(over: [0.05, 0.05, 0.1], tint: tint))
        #expect(!MosaicPalette.prefersLightText(over: [0.8, 0.85, 0.9], tint: tint))
    }

    @Test("Samples are a 24 x 14 reduction of the image")
    func samples() throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 40.0 / 255, green: 90.0 / 255, blue: 200.0 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        let samples = MosaicPalette.samples(of: try #require(context.makeImage()))
        #expect(samples.count == 24 * 14)
        #expect(samples.allSatisfy { near(SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) / 255, blue) })
    }
}
