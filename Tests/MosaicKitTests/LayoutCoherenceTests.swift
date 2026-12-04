import CoreGraphics
import Testing
@testable import MosaicKit

/// I-39, I-53: the settings are honored.
@Suite("Layout coherence")
struct LayoutCoherenceTests {
    static let layouts: [LayoutType] = [.classic]
    private static let sources: [CGFloat] = [16.0 / 9.0, 9.0 / 16.0, 4.0 / 3.0]
    private static let widths = [640, 1000, 2000, 3000, 5000, 10_000]
    private static let minutes: [Double] = [1, 5, 10, 15, 30, 60, 120]

    private static func layout(_ type: LayoutType, source: CGFloat, aspect: AspectRatio, width: Int,
                               density: DensityConfig, minutes: Double) -> (requested: Int, layout: MosaicLayout) {
        let processor = LayoutProcessor()
        let requested = processor.calculateThumbnailCount(
            duration: minutes * 60, width: width, density: density, layoutType: type, videoAR: source)
        return (requested, processor.calculateLayout(
            originalAspectRatio: source, mosaicAspectRatio: aspect, thumbnailCount: requested,
            mosaicWidth: width, density: density, layoutType: type))
    }

    // I-53 gave up "never fewer with a longer video": long videos step down, and the restored
    // custom grid picks the nearest count. Density and width are still checked, with the dips
    // that nearest-fit grids can make.
    @Test("A denser setting never gives far fewer thumbnails", arguments: layouts)
    func monotonic(type: LayoutType) {
        var drops: [String] = []
        for source in Self.sources {
            for aspect in AspectRatio.allCases {
                for width in Self.widths {
                    let counts = DensityConfig.allCases.map {
                        Self.layout(type, source: source, aspect: aspect, width: width, density: $0, minutes: 15).layout.thumbCount
                    }
                    // Under six tiles one tile is already more than 20 %.
                    if zip(counts, counts.dropFirst()).contains(where: { $0 >= 6 && Double($1) < 0.8 * Double($0) }) {
                        drops.append("\(source) \(aspect) \(width) \(counts)")
                    }
                }
            }
        }
        #expect(drops.isEmpty, "\(drops.count) drops, first: \(drops.prefix(3))")
    }

    @Test("Width, cell floor and bounds are honored", arguments: layouts)
    func honorsSettings(type: LayoutType) {
        for source in Self.sources {
            for aspect in AspectRatio.allCases {
                for width in Self.widths {
                    for density in [DensityConfig.xxl, .m, .xxs] {
                        let (_, layout) = Self.layout(type, source: source, aspect: aspect, width: width,
                                                              density: density, minutes: 15)
                        let name = "\(source) \(aspect) \(width) \(density.name)"
                        #expect(Int(layout.mosaicSize.width) == width, "\(name): \(layout.mosaicSize)")
                        #expect(layout.positions.count == layout.thumbCount && layout.thumbnailSizes.count == layout.thumbCount)
                        let narrowest = layout.thumbnailSizes.map(\.width).min() ?? 0
                        #expect(narrowest >= LayoutProcessor.minimumThumbnailWidth - 0.001, "\(name): \(narrowest)")
                        for (position, size) in zip(layout.positions, layout.thumbnailSizes) {
                            #expect(position.x >= 0 && position.y >= 0)
                            #expect(CGFloat(position.x) + size.width <= layout.mosaicSize.width + 1, "\(name)")
                            #expect(CGFloat(position.y) + size.height <= layout.mosaicSize.height + 1, "\(name)")
                        }
                    }
                }
            }
        }
    }

    @Test("Classic keeps close to the requested mosaic aspect",
          arguments: [LayoutType.classic])
    func aspect(type: LayoutType) {
        for source in Self.sources {
            for aspect in AspectRatio.allCases {
                for width in [2000, 5000] {
                    let layout = Self.layout(type, source: source, aspect: aspect, width: width,
                                             density: .m, minutes: 30).layout
                    let ratio = (layout.mosaicSize.width / layout.mosaicSize.height) / aspect.ratio
                    #expect(ratio > 0.8 && ratio < 1.25, "\(source) \(aspect) \(width): \(ratio)")
                }
            }
        }
    }

    @Test("A large classic request on a narrow mosaic still follows the aspect (I-39)")
    func classicNarrow() {
        let processor = LayoutProcessor()
        let layout = processor.calculateLayout(
            originalAspectRatio: 16.0 / 9.0, mosaicAspectRatio: .vertical, thumbnailCount: 219,
            mosaicWidth: 1000, density: .xs, layoutType: .classic)
        #expect(layout.mosaicSize.height > layout.mosaicSize.width)
    }
}
