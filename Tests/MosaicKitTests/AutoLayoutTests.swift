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

    static let reference = AutoScreen(pixelWidth: 2500, pixelHeight: 1406, scale: 1)
    static let densities: [DensityConfig] = [.xxl, .xl, .l, .m, .s, .xs, .xxs]

    private func target(_ screen: AutoScreen, source: CGFloat = 16.0 / 9.0, density: DensityConfig = .m,
                        minutes: Double = 30, overlay: Int = 0) -> Int {
        LayoutProcessor.autoTargetCount(screen: screen, sourceAspect: source, density: density,
                                        duration: minutes * 60, overlayHeight: overlay)
    }

    private func plan(_ screen: AutoScreen, source: CGFloat = 16.0 / 9.0, density: DensityConfig = .m,
                      minutes: Double = 30, overlay: Int = 0, maximumCells: Int? = nil) throws -> MosaicLayout {
        let result = LayoutProcessor().planAutoGrid(
            screen: screen, sourceAspect: source,
            targetCount: target(screen, source: source, density: density, minutes: minutes, overlay: overlay),
            spacing: 4, overlayHeight: overlay, maximumCells: maximumCells)
        guard case .layout(let layout, let width, _) = result else {
            Issue.record("infeasible: \(result)"); throw CancellationError()
        }
        #expect(width == screen.pixelWidth)
        #expect(Int(layout.mosaicSize.width) == screen.pixelWidth)
        #expect(Int(layout.mosaicSize.height) + overlay == screen.pixelHeight)
        return layout
    }

    @Test("Medium, 30 minutes, 2500 px wide asks for about 70 thumbnails (I-52)")
    func referenceTarget() throws {
        #expect(target(Self.reference) == 69)
        let layout = try plan(Self.reference)
        #expect((layout.rows, layout.cols) == (8, 9))
    }

    @Test("The target follows density and, slowly, duration (I-52)")
    func targetScales() {
        #expect(target(Self.reference, density: .xxl) == 17)
        #expect(target(Self.reference, density: .xxs) == 278)
        #expect(target(Self.reference, minutes: 2) == 28)
        #expect(target(Self.reference, minutes: 60) == 66)
        #expect(target(Self.reference, minutes: 600) == target(Self.reference, minutes: 180))
        let huge = AutoScreen(pixelWidth: 10_000, pixelHeight: 5625, scale: 1)
        #expect(target(huge, density: .xxs, minutes: 180) == 1000)
    }

    @Test("Past 30 minutes the densities move one step down, fully from 50 minutes (I-52)")
    func longVideosStepDown() {
        let at50 = Self.densities.map { target(Self.reference, density: $0, minutes: 50) }
        // The factors there are 0.125, 0.25, 0.5, 0.75, 1, 2, 3 times the cube-root duration.
        #expect(at50 == [10, 21, 41, 62, 82, 165, 247])
        // 30 minutes is unchanged; 40 is half way: factor 0.875 at Medium.
        #expect(target(Self.reference, minutes: 30) == 69)
        #expect(target(Self.reference, minutes: 40) == 67)
    }

    @Test("A timestamp label shows tenths on request (I-52)")
    func tenths() {
        #expect(ThumbnailProcessor.timestampLabel(seconds: 3_725.46, tenths: false) == "01:02:05")
        #expect(ThumbnailProcessor.timestampLabel(seconds: 3_725.46, tenths: true) == "01:02:05.4")
    }

    @Test("A phone is measured in points, so its thumbnails stay readable (I-52)")
    func phoneUsesPoints() {
        let points = AutoScreen(pixelWidth: 393, pixelHeight: 852, scale: 1)
        #expect(target(Self.phone) == target(points))
    }

    @Test("A longer video gets more thumbnails (I-52)", arguments: [phone, fiveK, notebook])
    func longerVideo(screen: AutoScreen) throws {
        #expect(try plan(screen, minutes: 2).thumbCount < plan(screen, minutes: 120).thumbCount)
    }

    @Test("Denser settings give more frames (I-52)", arguments: [reference, fiveK, notebook, phone])
    func densityOrdersCounts(screen: AutoScreen) throws {
        let counts = try Self.densities.map { try plan(screen, density: $0).thumbCount }
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $0 < $1 }, "\(counts)")
    }

    @Test("Neighbouring densities differ on a real phone with a header (I-52)")
    func phoneDensitiesDiffer() throws {
        let screen = AutoScreen(pixelWidth: 1206, pixelHeight: 2622, scale: 3)
        let counts = try Self.densities.map { try plan(screen, density: $0, overlay: 104).thumbCount }
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $0 < $1 }, "\(counts)")
    }

    @Test("The grid is centered and its frames keep the source shape (I-52)",
          arguments: [phone, fiveK, notebook, reference], [16.0 / 9.0, 9.0 / 16.0] as [CGFloat])
    func centered(screen: AutoScreen, source: CGFloat) throws {
        let layout = try plan(screen, source: source, overlay: 80)
        let first = try #require(layout.positions.first)
        let last = try #require(layout.positions.last)
        let size = layout.thumbnailSize
        #expect(abs(first.x - (Int(layout.mosaicSize.width) - last.x - Int(size.width))) <= 1)
        #expect(abs(first.y - (Int(layout.mosaicSize.height) - last.y - Int(size.height))) <= 1)
        #expect(first.x >= 0 && first.y >= 0)
        #expect(abs(size.width / size.height - source) / source < 0.02)
        #expect(layout.positions.count == layout.rows * layout.cols)
    }

    @Test("A small screen keeps frames at least the minimum side",
          arguments: [16.0 / 9.0, 9.0 / 16.0, 21.0 / 9.0] as [CGFloat])
    func minimumSide(source: CGFloat) throws {
        let tiny = AutoScreen(pixelWidth: 480, pixelHeight: 640, scale: 1)
        let layout = try plan(tiny, source: source, density: .xxs, minutes: 180, overlay: 40)
        #expect(layout.thumbnailSize.width >= 40 && layout.thumbnailSize.height >= 40)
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

    @Test("Fast timestamps allow one frame per second; accurate ones one per video frame (I-52)")
    func cellBudget() {
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: 30, accurate: false) == 30)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: 30, accurate: true) == 810)
        #expect(MetalMosaicGenerator.autoCellBudget(duration: 30, frameRate: nil, accurate: false) == 30)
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
