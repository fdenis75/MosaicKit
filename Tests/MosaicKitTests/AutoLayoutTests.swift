import CoreGraphics
import Testing
@testable import MosaicKit

@Suite("Auto layout (I-50)")
struct AutoLayoutTests {
    static let fiveK = AutoScreen(pixelWidth: 5120, pixelHeight: 2880, scale: 2)
    static let phone = AutoScreen(pixelWidth: 1179, pixelHeight: 2556, scale: 3)
    static let fullHD = AutoScreen(pixelWidth: 1920, pixelHeight: 1080, scale: 1)
    static let notebook = AutoScreen(pixelWidth: 3024, pixelHeight: 1964, scale: 2)

    private func plan(_ screen: AutoScreen, source: CGFloat = 16.0 / 9.0, density: DensityConfig = .m,
                      overlay: Int = 120, maximumCells: Int? = nil) throws -> MosaicLayout {
        let result = LayoutProcessor().planAutoGrid(
            screen: screen, sourceAspect: source, density: density, spacing: 4,
            overlayHeight: overlay, maximumCells: maximumCells)
        guard case .layout(let layout, let width, _) = result else {
            Issue.record("infeasible: \(result)"); throw CancellationError()
        }
        #expect(width == screen.pixelWidth)
        #expect(Int(layout.mosaicSize.height) + overlay == screen.pixelHeight)
        return layout
    }

    @Test("Frames reach the minimum width, and one more row or column would break it",
          arguments: [fiveK, phone, fullHD, notebook], [16.0 / 9.0, 9.0 / 16.0, 4.0 / 3.0, 21.0 / 9.0] as [CGFloat])
    func maximalGrid(screen: AutoScreen, source: CGFloat) throws {
        let layout = try plan(screen, source: source)
        let minimum = 200 * screen.scale
        let frame = layout.thumbnailSize
        // A screen narrower than one minimum frame gets one column.
        if layout.cols > 1 { #expect(frame.width >= minimum.rounded(.down)) }
        #expect(abs(frame.width / frame.height - source) / source < 0.01)
        let nextSlotWidth = (screen.pixelWidth - layout.cols * 4) / (layout.cols + 1)
        #expect(CGFloat(nextSlotWidth) < minimum)
        let areaHeight = screen.pixelHeight - 120
        let nextSlotHeight = (areaHeight - layout.rows * 4) / (layout.rows + 1)
        #expect(CGFloat(nextSlotHeight) < (minimum / source).rounded(.up))
        #expect(layout.positions.count == layout.rows * layout.cols)
    }

    @Test("Denser settings never give fewer frames")
    func densityOrdersCounts() throws {
        let counts = try [DensityConfig.xxl, .xl, .l, .m, .s, .xs, .xxs].map {
            try plan(Self.fiveK, density: $0).thumbCount
        }
        #expect(counts == counts.sorted())
        #expect(counts.first != counts.last)
    }

    @Test("A frame budget enlarges the cells instead of failing")
    func frameBudget() throws {
        #expect(try plan(Self.fiveK, maximumCells: 135).thumbCount <= 135)
        #expect(try plan(Self.fiveK, maximumCells: 1).thumbCount == 1)
    }

    @Test("Without a screen the canvas is the configured width and aspect")
    func fallback() {
        let screen = AutoScreen.fallback(width: 1920, aspectRatio: .widescreen)
        #expect(screen == AutoScreen(pixelWidth: 1920, pixelHeight: 1080, scale: 1))
    }
}
