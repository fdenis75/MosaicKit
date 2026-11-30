import CoreGraphics
import Foundation
import Synchronization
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

    // MARK: - Renderer

    private let blue = CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1)
    private let night = CGColor(srgbRed: 13.0 / 255, green: 13.0 / 255, blue: 26.0 / 255, alpha: 1)
    private let paper = CGColor(srgbRed: 0.85, green: 0.88, blue: 0.9, alpha: 1)

    private func solid(_ color: CGColor, _ width: Int = 64, _ height: Int = 36) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> Data {
        try #require(image.dataProvider?.data as Data?)
    }

    private func rgba(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let data = try pixels(image)
        let offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<offset + 4])
    }

    /// One 64 × 36 tile in the middle of a 320 × 180 mosaic, or one tile per quadrant.
    private func layout(tiles: Int = 1) -> MosaicLayout {
        let size = CGSize(width: 64, height: 36)
        let positions: [(x: Int, y: Int)] = tiles == 1
            ? [(x: 128, y: 72)]
            : [(x: 32, y: 32), (x: 224, y: 32), (x: 32, y: 112), (x: 224, y: 112)]
        return MosaicLayout(rows: 1, cols: tiles, thumbnailSize: size,
                            positions: positions, thumbCount: tiles,
                            thumbnailSizes: Array(repeating: size, count: tiles),
                            mosaicSize: CGSize(width: 320, height: 180))
    }

    private func stream(_ frames: [(Int, CGImage)]) -> AsyncThrowingStream<(Int, CGImage), Error> {
        AsyncThrowingStream { continuation in
            for frame in frames { continuation.yield(frame) }
            continuation.finish()
        }
    }

    /// Records the text color each header drawing was asked for.
    private final class TextColors: Sendable {
        let values = Mutex<[MosaicColor?]>([])
    }

    private func render(frame color: CGColor, config: MosaicConfiguration,
                        header textColors: TextColors? = nil) async throws -> CGImage {
        let strip = try solid(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0), 320, 24)
        let header: MetadataHeader? = textColors.map { record in
            (height: 24, draw: { textColor in
                record.values.withLock { $0.append(textColor) }
                return strip
            })
        }
        return try await MetalImageProcessor().renderMosaic(
            stream: stream([(0, try solid(color))]), layout: layout(), config: config,
            header: header, backgroundSamples: nil, progressHandler: nil)
    }

    @Test("A single-color movie gets an opaque background of that color (I-48)")
    func singleColorMovieGivesOpaqueMatchingBackground() async throws {
        let mosaic = try await render(frame: blue, config: .default)
        let data = try pixels(mosaic)
        #expect(stride(from: 3, to: data.count, by: 4).allSatisfy { data[$0] == 255 })
        for point in [(4, 4), (315, 175)] {
            let pixel = try rgba(mosaic, point.0, point.1)
            let tile = try rgba(mosaic, 160, 90)
            #expect(zip(pixel, tile).allSatisfy { abs(Int($0) - Int($1)) <= 6 })
        }
    }

    @Test("A dark movie gives white header text")
    func darkFramesGiveWhiteHeaderText() async throws {
        let record = TextColors()
        let mosaic = try await render(frame: night, config: .default, header: record)
        #expect(mosaic.height == 204)
        #expect(record.values.withLock { $0 } == [MosaicColor(red: 1, green: 1, blue: 1)])
    }

    @Test("A light movie gives black header text")
    func lightFramesGiveBlackHeaderText() async throws {
        let record = TextColors()
        _ = try await render(frame: paper, config: .default, header: record)
        #expect(record.values.withLock { $0 } == [MosaicColor(red: 0, green: 0, blue: 0)])
    }

    @Test("A solid background keeps the configured color and the header's own text color")
    func solidBackgroundUnchanged() async throws {
        var config = MosaicConfiguration.default
        config.useMovieColorsForBg = false
        config.backgroundColor = MosaicColor(red: 1, green: 0, blue: 0)
        let record = TextColors()
        let mosaic = try await render(frame: blue, config: config, header: record)
        #expect(try rgba(mosaic, 4, 100) == [255, 0, 0, 255])
        #expect(record.values.withLock { $0 } == [nil])
    }

    @Test("Frames arriving in another order give the same mosaic")
    func arrivalOrderDoesNotChangeTheMosaic() async throws {
        let frames = try [blue, night, paper, CGColor(srgbRed: 0.7, green: 0.4, blue: 0.2, alpha: 1)]
            .enumerated().map { ($0.offset, try solid($0.element)) }
        let processor = try MetalImageProcessor()
        var results: [Data] = []
        for order in [frames, Array(frames.reversed())] {
            let mosaic = try await processor.renderMosaic(
                stream: stream(order), layout: layout(tiles: 4), config: .default,
                header: nil, backgroundSamples: nil, progressHandler: nil)
            results.append(try pixels(mosaic))
        }
        #expect(results[0] == results[1])
    }
}
