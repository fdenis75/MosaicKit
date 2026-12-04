import CoreGraphics
import Testing
@testable import MosaicKit

@Suite("Classic and custom (I-53)")
struct ClassicCustomTests {
    private func layout(_ type: LayoutType, count: Int, maximum: Int? = nil,
                        source: CGFloat = 16.0 / 9.0) -> MosaicLayout {
        LayoutProcessor().calculateLayout(
            originalAspectRatio: source, mosaicAspectRatio: .widescreen, thumbnailCount: count,
            mosaicWidth: 2500, density: .m, layoutType: type, maximumCount: maximum)
    }

    @Test("Classic uses the auto formula on its canvas; custom keeps the 1.19 count", arguments: [
        (LayoutType.classic, 69), (.custom, 87),
    ])
    func target(type: LayoutType, expected: Int) {
        let count = LayoutProcessor().calculateThumbnailCount(
            duration: 1800, width: 2500, density: .m, layoutType: type, videoAR: 16.0 / 9.0)
        #expect(count == expected)
    }

    @Test("Classic takes the grid nearest the count and the aspect")
    func classic() {
        let result = layout(.classic, count: 69)
        #expect((result.rows, result.cols) == (8, 8))
        #expect(result.mosaicSize.width == 2500)
    }

    @Test("Classic never exceeds the frame budget", arguments: [1, 3, 8, 19, 46, 60])
    func budget(maximum: Int) {
        #expect(layout(.classic, count: 300, maximum: maximum).thumbCount <= maximum)
    }

    @Test("Custom has equal small zones around centered large rows", arguments: [30, 70, 200])
    func custom(count: Int) throws {
        let result = layout(.custom, count: count)
        let small = try #require(result.thumbnailSizes.map(\.width).min())
        let large = result.thumbnailSizes.indices.filter { result.thumbnailSizes[$0].width > small + 1 }
        let first = try #require(large.first)
        let last = try #require(large.last)
        #expect(first == result.thumbnailSizes.count - 1 - last)
    }

    @Test("Custom always ends at the mosaic aspect, centered, with automatic gaps between 2 % and 5 %",
          arguments: [28, 42, 110, 300], [0, 60, 120, 300])
    func fitted(count: Int, overlay: Int) throws {
        let result = LayoutProcessor().calculateLayout(
            originalAspectRatio: 16.0 / 9.0, mosaicAspectRatio: .widescreen, thumbnailCount: count,
            mosaicWidth: 2500, density: .l, layoutType: .custom, overlayHeight: overlay)
        let canvas = result.mosaicSize
        #expect(Int(canvas.height) == 1406 - overlay)
        let frames = zip(result.positions, result.thumbnailSizes).map {
            CGRect(x: CGFloat($0.x), y: CGFloat($0.y), width: $1.width, height: $1.height)
        }
        let left = try #require(frames.map(\.minX).min())
        let right = canvas.width - (try #require(frames.map(\.maxX).max()))
        let top = try #require(frames.map(\.minY).min())
        let bottom = canvas.height - (try #require(frames.map(\.maxY).max()))
        #expect(left >= 0 && top >= 0)
        #expect(abs(left - right) <= 2 && abs(top - bottom) <= 2, "\(left) \(right) \(top) \(bottom)")
        let row = frames.filter { $0.minY == top }
        for (a, b) in zip(row, row.dropFirst()) {
            let gap = b.minX - a.maxX
            #expect(gap >= LayoutProcessor.automaticGap(a.width) - 2 && gap <= LayoutProcessor.maximumGap(a.width) + 1)
        }
        for frame in frames {
            #expect(abs(frame.width / frame.height - 16.0 / 9.0) < 0.01)
        }
    }

    @Test("A set spacing is the gap between columns and between rows", arguments: [
        LayoutType.auto, .classic, .custom,
    ], [CGFloat(0), 10, 24])
    func enforced(type: LayoutType, spacing: CGFloat) throws {
        let result = LayoutProcessor().calculateLayout(
            originalAspectRatio: 16.0 / 9.0, mosaicAspectRatio: .widescreen, thumbnailCount: 42,
            mosaicWidth: 2500, density: .m, layoutType: type, spacing: spacing)
        let frames = zip(result.positions, result.thumbnailSizes).map {
            CGRect(x: CGFloat($0.x), y: CGFloat($0.y), width: $1.width, height: $1.height)
        }
        let top = try #require(frames.map(\.minY).min())
        let row = frames.filter { $0.minY == top }
        try #require(row.count > 1)
        for (a, b) in zip(row, row.dropFirst()) {
            #expect(abs(b.minX - a.maxX - spacing) <= 1.5)
        }
        let nextTop = try #require(frames.map(\.minY).filter { $0 > top }.min())
        #expect(abs(nextTop - (top + row[0].height) - spacing) <= 1.5)
    }

    @Test("The default spacing is automatic and valid; other negatives are not")
    func defaults() throws {
        #expect(LayoutConfiguration().spacing == LayoutConfiguration.automaticSpacing)
        #expect(LayoutConfiguration.fixedGrid(rows: 2, columns: 2).spacing == -1)
        var config = MosaicConfiguration()
        try config.validate()
        config.layout.spacing = -2
        #expect(throws: MosaicError.self) { try config.validate() }
    }

    @Test("Automatic gaps are 2 % to 5 % of the frame on each axis",
          arguments: [LayoutType.auto, .classic], [20, 42, 110, 300])
    func automaticGaps(type: LayoutType, count: Int) throws {
        let result = LayoutProcessor().calculateLayout(
            originalAspectRatio: 16.0 / 9.0, mosaicAspectRatio: .widescreen, thumbnailCount: count,
            mosaicWidth: 2500, density: .m, layoutType: type)
        let size = try #require(result.thumbnailSizes.first)
        try #require(result.cols > 1 && result.rows > 1)
        let gapX = CGFloat(result.positions[1].x - result.positions[0].x) - size.width
        let gapY = CGFloat(result.positions[result.cols].y - result.positions[0].y) - size.height
        #expect(gapX >= LayoutProcessor.automaticGap(size.width) - 1.5)
        #expect(gapX <= LayoutProcessor.maximumGap(size.width) + 1)
        #expect(gapY >= LayoutProcessor.automaticGap(size.height) - 1.5)
        #expect(gapY <= LayoutProcessor.maximumGap(size.height) + 1)
    }
}
