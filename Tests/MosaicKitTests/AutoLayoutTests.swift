import CoreGraphics
import Foundation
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

    @Test("Frames reach the minimum width, and one more column would break it",
          arguments: [fiveK, phone, fullHD, notebook], [16.0 / 9.0, 9.0 / 16.0, 4.0 / 3.0, 21.0 / 9.0] as [CGFloat])
    func maximalGrid(screen: AutoScreen, source: CGFloat) throws {
        let layout = try plan(screen, source: source)
        let shortSide = Double(min(screen.pixelWidth, screen.pixelHeight)) / Double(screen.scale)
        // Density M: the base width divided by √0.5.
        let minimum = LayoutProcessor.autoBaseFrameWidth(shortSidePoints: shortSide) / 0.5.squareRoot() * screen.scale
        let frame = layout.thumbnailSize
        // A screen narrower than one minimum frame gets one column.
        if layout.cols > 1 { #expect(frame.width >= minimum.rounded(.down)) }
        #expect(abs(frame.width / frame.height - source) / source < 0.01)
        let nextSlotWidth = (screen.pixelWidth - layout.cols * 4) / (layout.cols + 1)
        #expect(CGFloat(nextSlotWidth) < minimum)
        #expect(layout.positions.count == layout.rows * layout.cols)
    }

    @Test("Cells follow the frame's shape: a phone column is not mostly blank (I-51)",
          arguments: [phone, fiveK, notebook], [DensityConfig.xxl, .m, .xxs])
    func cellsHugFrames(screen: AutoScreen, density: DensityConfig) throws {
        let layout = try plan(screen, density: density)
        let cellHeight = Double(screen.pixelHeight - 120) / Double(layout.rows)
        let frameHeight = Double(layout.thumbnailSize.height)
        // One row more would have fit only if the frames were smaller than they are.
        #expect(frameHeight / cellHeight > 0.6)
    }

    @Test("The base frame width follows the screen's shorter side, within 100 to 300 points (I-51)")
    func baseWidth() {
        #expect(LayoutProcessor.autoBaseFrameWidth(shortSidePoints: 393) == 100)
        #expect(LayoutProcessor.autoBaseFrameWidth(shortSidePoints: 800) == 160)
        #expect(LayoutProcessor.autoBaseFrameWidth(shortSidePoints: 1440) == 288)
        #expect(LayoutProcessor.autoBaseFrameWidth(shortSidePoints: 4000) == 300)
    }

    @Test("Frame counts stay readable from a phone to a 5K display (I-51)")
    func countsStayBounded() throws {
        for screen in [Self.phone, Self.notebook, Self.fiveK] {
            let xxl = try plan(screen, density: .xxl).thumbCount
            let xxs = try plan(screen, density: .xxs).thumbCount
            #expect((2...12).contains(xxl))
            #expect((40...160).contains(xxs))
        }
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

    // MARK: - Generator, header and file name

    private func config(_ screen: AutoScreen, directory: URL? = nil) -> MosaicConfiguration {
        var config = MosaicConfiguration(width: 1000, density: .xxl, format: .jpeg,
                                         layout: LayoutConfiguration(layoutType: .auto))
        config.pinnedScreen = screen
        config.outputdirectory = directory
        config.overwrite = false
        return config
    }

    private func testVideo() async throws -> VideoInput {
        let url = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
        return try await VideoInput(from: url)
    }

    @Test("The file name carries the screen size")
    func token() {
        #expect(config(Self.fullHD).configurationHash.hasSuffix("_auto-1920x1080"))
        #expect(config(Self.fiveK).configurationHash.hasSuffix("_auto-5120x2880@2x"))
        // Same pixels, another scale: another frame size, so another picture and another name.
        let unscaled = AutoScreen(pixelWidth: 5120, pixelHeight: 2880, scale: 1)
        #expect(config(unscaled).configurationHash.hasSuffix("_auto-5120x2880"))
    }

    @Test("The hash leaves out the ignored width and aspect ratio")
    func hashOmitsIgnoredValues() {
        #expect(config(Self.fiveK).configurationHash == "XXL_auto-5120x2880@2x")
        #expect(config(Self.fullHD).configurationHash == "XXL_auto-1920x1080")
    }

    @Test("A header taller than the screen makes a taller image instead of failing")
    func oversizedHeader() async throws {
        var config = config(Self.fullHD)
        config.overlay.header.height = .fixed(1100)
        let image = try await MetalMosaicGenerator().generateMosaicImage(for: testVideo(), config: config)
        #expect(image.width == 1920)
        #expect(image.height > 1100 + 40)
    }

    @Test("Fast timestamps allow one frame per half second; accurate ones one per video frame")
    func cellBudget() {
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: 30, accurate: false) == 54)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: 30, accurate: true) == 810)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: nil, accurate: false) == 54)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: 1, accurate: false) == 27)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: nil, accurate: true) == nil)
    }

    @Test("The mosaic is exactly the screen's size, header and ColorDNA strip included",
          arguments: [fullHD, phone, notebook],
          [(true, false, 24.0), (false, false, 24.0), (true, true, 80.0)])
    func outputIsScreenSized(screen: AutoScreen, overlays: (header: Bool, strip: Bool, height: Double)) async throws {
        var config = config(screen)
        config.includeMetadata = overlays.header
        config.overlay.colorDNA.show = overlays.strip
        config.overlay.colorDNA.height = overlays.height
        let image = try await MetalMosaicGenerator().generateMosaicImage(for: testVideo(), config: config)
        #expect(image.width == screen.pixelWidth)
        #expect(image.height == screen.pixelHeight)
    }

    @Test("A second run without overwrite reuses the file", arguments: [fullHD, phone, notebook])
    func secondRunReusesTheFile(screen: AutoScreen) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = config(screen, directory: directory)
        config.runDate = Date(timeIntervalSince1970: 1_800_000_000)
        let video = try await testVideo()
        let generator = try MetalMosaicGenerator()
        let first = try await generator.generate(for: video, config: config)
        let written = try FileManager.default.attributesOfItem(atPath: first.path)[.modificationDate] as? Date
        let second = try await generator.generate(for: video, config: config)
        #expect(first == second)
        #expect(first.deletingLastPathComponent().lastPathComponent.contains("auto-\(screen.pixelWidth)x\(screen.pixelHeight)"))
        #expect(try FileManager.default.attributesOfItem(atPath: second.path)[.modificationDate] as? Date == written)
    }

    @Test("forIphone keeps the iPhone layout")
    func forIphoneKeepsThePhoneLayout() async throws {
        let image = try await MetalMosaicGenerator().generateMosaicImage(
            for: testVideo(), config: config(Self.fullHD), forIphone: true)
        #expect(image.width == 1200)
    }

    @Test("Auto samples uniformly, except as an iPhone mosaic")
    func sampling() {
        let config = config(Self.fullHD)
        #expect(MetalMosaicGenerator.samplingPolicy(for: config) == .uniform)
        #expect(MetalMosaicGenerator.samplingPolicy(for: config, forIphone: true) == .weighted)
    }
}
