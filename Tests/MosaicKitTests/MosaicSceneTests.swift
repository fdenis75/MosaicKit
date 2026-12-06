import Foundation
import CoreGraphics
import Synchronization
import Testing
@testable import MosaicKit

// MARK: - Helpers

private actor CallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Serves fixed segments and counts how often it is asked.
private struct CountingProvider: SceneAnalysisProviding {
    let segments: [SceneSegment]
    let duration: Double
    let counter = CallCounter()

    func analysis(for source: SceneSource) async throws -> SceneAnalysis {
        try await analysisResult(for: source).analysis
    }

    func analysisResult(for source: SceneSource) async throws -> SceneAnalysisResult {
        await counter.increment()
        let analysis = SceneAnalysis(
            fingerprint: "test", detector: FixedShotsProvider.identity, capabilities: SceneCapabilities(),
            duration: duration, segments: segments, createdAt: Date(timeIntervalSince1970: 0), detectionSeconds: 0)
        return SceneAnalysisResult(analysis: analysis, cacheHit: true)
    }
}

private struct ThrowingProvider: SceneAnalysisProviding {
    let error: any Error
    func analysis(for source: SceneSource) async throws -> SceneAnalysis { throw error }
}

private final class StatusLog: Sendable {
    private let statuses = Mutex<[MosaicGenerationStatus]>([])
    func append(_ status: MosaicGenerationStatus) { statuses.withLock { $0.append(status) } }
    var all: [MosaicGenerationStatus] { statuses.withLock { $0 } }
}

private func shot(_ start: Double, _ duration: Double, boundary: SceneSegment.Boundary = .hardCut) -> SceneSegment {
    SceneSegment(kind: .shot, start: start, duration: duration, boundaryBefore: start == 0 ? .start : boundary)
}

private func shotPlan(_ slots: [(index: Int, start: Double, duration: Double, count: Int)], total: Int? = nil) -> ShotPlan {
    ShotPlan(
        slots: slots.map { ShotSlot(shotIndex: $0.index, start: $0.start, duration: $0.duration, sampleCount: $0.count) },
        shotsTotal: total ?? slots.count, shotsShown: slots.count, outcome: .applied)
}

/// Three shots over the 87.3 s fixture.
private let fixtureShots = [shot(0, 20), shot(20, 25), shot(45, 42.32)]

private func fixtureVideo() async throws -> VideoInput {
    let url = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"),
                           "Missing test fixture test_video.mp4")
    return try await VideoInput(from: url)
}

private func sceneConfig(output: URL? = nil, scenes: SceneOptions = SceneOptions(mode: .on, writeSidecar: false)) -> MosaicConfiguration {
    var config = MosaicConfiguration(
        width: 1600, density: .xxl, format: .jpeg,
        layout: LayoutConfiguration(aspectRatio: .widescreen, layoutType: .custom),
        includeMetadata: true, useAccurateTimestamps: false, compressionQuality: 0.5,
        outputdirectory: output)
    config.gifMode = .disabled
    config.scenes = scenes
    return config
}

/// A solid-colour image; the probe reads single pixels back.
private func solidImage(width: Int, height: Int) throws -> CGImage {
    let space = CGColorSpaceCreateDeviceRGB()
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try #require(context.makeImage())
}

/// Red, green, blue of the pixel at `x`, `y` counted from the top-left.
private func pixel(_ image: CGImage, x: Int, y: Int) throws -> (r: Int, g: Int, b: Int) {
    let space = CGColorSpaceCreateDeviceRGB()
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(
        data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
}

// MARK: - Pure plan adapter

@Suite("Mosaic scene plan")
struct MosaicScenePlanTests {
    @Test func timesAreStrictlyIncreasingAndInsideShots() {
        let plan = shotPlan([(0, 1, 18, 3), (1, 21, 22, 4), (2, 46, 40, 5)])
        let times = MosaicScenePlan.times(plan: plan, cellCount: 12)
        #expect(times.count == 12)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        var cursor = 0
        for slot in plan.slots {
            for _ in 0..<slot.sampleCount {
                #expect(times[cursor] > slot.start && times[cursor] < slot.start + slot.duration)
                cursor += 1
            }
        }
    }

    @Test func kSamplesSitAtSliceCentres() {
        let plan = shotPlan([(0, 10, 8, 4), (1, 30, 6, 1)])
        let times = MosaicScenePlan.times(plan: plan, cellCount: 5)
        #expect(times.count == 5)
        for (j, expected) in [11.0, 13.0, 15.0, 17.0].enumerated() { #expect(abs(times[j] - expected) < 1e-9) }
        #expect(abs(times[4] - 33.0) < 1e-9)
        #expect(MosaicScenePlan.cellShotIndex(plan: plan) == [0, 0, 0, 0, 1])
    }

    @Test func mismatchedOrLegacyPlanGivesNoTimes() {
        let plan = shotPlan([(0, 1, 18, 3), (1, 21, 22, 4)])
        #expect(MosaicScenePlan.times(plan: plan, cellCount: 9).isEmpty)
        let legacy = ShotPlan(slots: [], shotsTotal: 1, shotsShown: 0, outcome: .noCuts)
        #expect(MosaicScenePlan.times(plan: legacy, cellCount: 7).isEmpty)
    }

    @Test func minimumShotFollowsFpsAndOverride() {
        #expect(MosaicScenePlan.minimumShot(options: SceneOptions(mode: .on), fps: 30) == 0.5)
        #expect(abs(MosaicScenePlan.minimumShot(options: SceneOptions(mode: .on), fps: 4) - 0.75) < 1e-9)
        #expect(MosaicScenePlan.minimumShot(options: SceneOptions(mode: .on), fps: nil) == 0.5)
        #expect(MosaicScenePlan.minimumShot(options: SceneOptions(mode: .on, minimumShotDuration: 2), fps: 30) == 2)
    }

    @Test func resolveOneShotIsLegacy() async throws {
        let provider = CountingProvider(segments: [shot(0, 60)], duration: 60)
        let source = SceneSource(url: URL(fileURLWithPath: "/dev/null"), duration: 60, fps: 30, pixelSize: CGSize(width: 1280, height: 720))
        let resolution = try await MosaicScenePlan.resolve(provider: provider, source: source,
                                                           options: SceneOptions(mode: .on), cellCount: 20)
        #expect(resolution.times.isEmpty)
        #expect(resolution.report?.outcome == .noCuts)
        #expect(resolution.report?.shotsTotal == 1)
    }

    @Test func resolveVideoUnderFiveSecondsNeverAsksTheProvider() async throws {
        let provider = CountingProvider(segments: [shot(0, 2), shot(2, 2)], duration: 4)
        let source = SceneSource(url: URL(fileURLWithPath: "/dev/null"), duration: 4, fps: 30, pixelSize: CGSize(width: 1280, height: 720))
        let resolution = try await MosaicScenePlan.resolve(provider: provider, source: source,
                                                           options: SceneOptions(mode: .on), cellCount: 4)
        #expect(resolution.times.isEmpty)
        #expect(resolution.report == nil)
        #expect(await provider.counter.value == 0)
    }

    @Test func resolveAppliedFillsEveryCell() async throws {
        let provider = CountingProvider(segments: fixtureShots, duration: 87.32)
        let source = SceneSource(url: URL(fileURLWithPath: "/dev/null"), duration: 87.32, fps: 29.97, pixelSize: CGSize(width: 1280, height: 720))
        let resolution = try await MosaicScenePlan.resolve(provider: provider, source: source,
                                                           options: SceneOptions(mode: .on), cellCount: 30)
        #expect(resolution.times.count == 30)
        #expect(resolution.shotIndexByCell.count == 30)
        #expect(Set(resolution.shotIndexByCell) == [0, 1, 2])
        #expect(resolution.report?.outcome == .applied)
        #expect(resolution.report?.shotsTotal == 3)
        #expect(resolution.report?.shotsShown == 3)
        #expect(resolution.report?.cacheHit == true)
    }
}

// MARK: - Overlay

@Suite("Scene mark overlay")
struct SceneMarkOverlayTests {
    private let cells = (0..<4).map { CGRect(x: $0 * 100, y: 0, width: 100, height: 100) }

    @Test func markerOverlayDrawsDividersOnlyAtShotChanges() throws {
        let image = try solidImage(width: 400, height: 100)
        let drawn = try #require(SceneMarkOverlay.apply(
            to: image, cells: cells, shotIndexByCell: [0, 0, 1, 1], marking: [.divider],
            headerText: nil, headerHeight: 0))
        let atChange = try pixel(drawn, x: 200, y: 50)
        #expect(atChange.r > 128 && atChange.g > 128 && atChange.b > 128)
        for x in [100, 300, 50, 250] {
            let quiet = try pixel(drawn, x: x, y: 50)
            #expect(quiet.r == 0 && quiet.g == 0 && quiet.b == 0, "unexpected mark at x=\(x)")
        }
    }

    @Test func singleShotDrawsNothing() throws {
        let image = try solidImage(width: 400, height: 100)
        #expect(SceneMarkOverlay.apply(
            to: image, cells: cells, shotIndexByCell: [0, 0, 0, 0], marking: [.divider, .badge, .border],
            headerText: "1 shots (1 shown)", headerHeight: 0) == nil)
    }

    @Test func unevenLayoutOmitsDividers() throws {
        var config = MosaicConfiguration(layout: LayoutConfiguration(aspectRatio: .widescreen, layoutType: .uneven))
        config.sceneMarking = [.divider]
        #expect(!config.effectiveSceneMarking.contains(.divider))
        let image = try solidImage(width: 400, height: 100)
        let drawn = SceneMarkOverlay.apply(
            to: image, cells: cells, shotIndexByCell: [0, 0, 1, 1], marking: config.effectiveSceneMarking,
            headerText: nil, headerHeight: 0)
        #expect(drawn == nil)
    }

    @Test func badgeMarksTheFirstCellOfEachShot() {
        #expect(SceneMarkOverlay.badgeCells(shotIndexByCell: [3, 3, 7, 7, 7, 9]) == [0, 2, 5])
        #expect(SceneMarkOverlay.badgeCells(shotIndexByCell: []).isEmpty)
    }

    @Test func dividerSegmentsFollowShotChanges() {
        let segments = SceneMarkOverlay.dividerSegments(cells: cells, shotIndexByCell: [0, 0, 1, 1])
        #expect(segments.count == 1)
        #expect(segments[0].midX == 200)
    }

    @Test func headerShowsShotCounts() {
        #expect(SceneMarkOverlay.headerText(shotsTotal: 990, shotsShown: 100) == "990 shots (100 shown)")
        #expect(SceneMarkOverlay.headerText(shotsTotal: 3, shotsShown: 3) == "3 shots (3 shown)")
    }
}

// MARK: - Generator wiring

@Suite("Mosaic scene planning in the generator")
struct MosaicSceneGeneratorTests {
    @Test func cellCountNeverChanges() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: CountingProvider(segments: fixtureShots, duration: 87.32))
        var off = sceneConfig(); off.scenes = .off
        let on = sceneConfig()
        let planOff = try await generator.planMosaic(for: video, config: off, forIphone: false, progressHandler: nil)
        let planOn = try await generator.planMosaic(for: video, config: on, forIphone: false, progressHandler: nil)
        #expect(planOn.layout.positions.count == planOff.layout.positions.count)
        guard case .explicit(let times) = planOn.sampling else { Issue.record("expected explicit sampling"); return }
        #expect(times.count == planOn.layout.positions.count)
        #expect(planOn.sceneReport?.outcome == .applied)
        #expect(planOff.sceneReport == nil)
    }

    @Test func oneShotMatchesLegacyTimes() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: CountingProvider(segments: [shot(0, 87.32)], duration: 87.32))
        var off = sceneConfig(); off.scenes = .off
        let planOff = try await generator.planMosaic(for: video, config: off, forIphone: false, progressHandler: nil)
        let planOn = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
        #expect(planOn.sampling == planOff.sampling)
        #expect(planOn.sampling == MetalMosaicGenerator.samplingPolicy(for: off))
        #expect(planOn.sceneReport?.outcome == .noCuts)
        #expect(planOn.cellShotIndex.isEmpty)
    }

    @Test func scenesOffPlanMakesNoProviderCall() async throws {
        let video = try await fixtureVideo()
        let provider = CountingProvider(segments: fixtureShots, duration: 87.32)
        let generator = try MetalMosaicGenerator(sceneProvider: provider)
        var off = sceneConfig(); off.scenes = .off
        _ = try await generator.planMosaic(for: video, config: off, forIphone: false, progressHandler: nil)
        #expect(await provider.counter.value == 0)
    }

    @Test func detectorFailureThrowsTypedErrorNotLegacyFallback() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: ThrowingProvider(error: SceneDetectionError.decodingFailed))
        do {
            _ = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
            Issue.record("expected a throw")
        } catch let error as MosaicError {
            guard case .sceneDetectionFailed(.decodingFailed) = error else { Issue.record("wrong case \(error)"); return }
        }
    }

    @Test func missingDetectorThrowsTyped() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: ThrowingProvider(error: SceneDetectionError.noDetectorAvailable))
        await #expect(throws: MosaicError.self) {
            _ = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
        }
    }

    @Test func cancellationReportsCancelled() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: ThrowingProvider(error: CancellationError()))
        do {
            _ = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
            Issue.record("expected a throw")
        } catch is CancellationError {
            // The coordinator reports `.cancelled` for this, like every other cancellation.
        }
    }

    @Test func statusSequenceIncludesDetectingScenesFirst() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: CountingProvider(segments: fixtureShots, duration: 87.32))
        let log = StatusLog()
        _ = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false) { log.append($0.status) }
        #expect(log.all.first == .detectingScenes)
        #expect(log.all.contains(.computingLayout))

        var off = sceneConfig(); off.scenes = .off
        let quiet = StatusLog()
        _ = try await generator.planMosaic(for: video, config: off, forIphone: false) { quiet.append($0.status) }
        #expect(!quiet.all.contains(.detectingScenes))
    }

    @Test func existingOutputSkipsDetection() async throws {
        let video = try await fixtureVideo()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitSceneSkip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let provider = CountingProvider(segments: fixtureShots, duration: 87.32)
        let generator = try MetalMosaicGenerator(sceneProvider: provider)
        var config = sceneConfig(output: outputDir)
        config.overwrite = false
        config.runDate = Date()  // the name looked up and the one saved must match
        let first = try await generator.generate(for: video, config: config)
        let callsAfterFirst = await provider.counter.value
        #expect(callsAfterFirst == 1)
        let second = try await generator.generate(for: video, config: config)
        #expect(second == first)
        #expect(await provider.counter.value == callsAfterFirst)
    }

    @Test func sceneMosaicRendersWithTheSameSizeAsLegacy() async throws {
        let video = try await fixtureVideo()
        let generator = try MetalMosaicGenerator(sceneProvider: CountingProvider(segments: fixtureShots, duration: 87.32))
        var off = sceneConfig(); off.scenes = .off
        let legacy = try await generator.generateMosaicImage(for: video, config: off)
        let scened = try await generator.generateMosaicImage(for: video, config: sceneConfig())
        #expect(scened.width == legacy.width)
        #expect(scened.height == legacy.height)
    }
}

// MARK: - Choosing the cache folder

private struct StubDetector: SceneDetector {
    var identity = SceneDetectorIdentity(id: "mosaic-cache-stub", version: "1", algorithmVersion: 1)
    let calls = CallCounter()

    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] {
        await calls.increment()
        return fixtureShots
    }
}

@Suite("Mosaic scene cache folder")
struct MosaicSceneCacheFolderTests {
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mosaic-scene-cache-\(UUID().uuidString)", isDirectory: true)
    }

    private func analysisFiles(in root: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
    }

    @Test func customRootReceivesTheAnalysisAndSecondRunIsACacheHit() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = try await fixtureVideo()
        let detector = StubDetector()
        let registry = SceneDetectorRegistry()
        registry.register(detector)

        let first = try MetalMosaicGenerator(sceneCache: DiskSceneCache(root: root), detectors: registry)
        let planA = try await first.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
        #expect(planA.sceneReport?.cacheHit == false)
        #expect(await detector.calls.value == 1)
        #expect(analysisFiles(in: root).count == 1)

        // A new generator on the same folder reads the file: no detector call.
        let second = try MetalMosaicGenerator(sceneCache: DiskSceneCache(root: root), detectors: registry)
        let planB = try await second.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
        #expect(planB.sceneReport?.cacheHit == true)
        #expect(await detector.calls.value == 1)
        #expect(planB.sampling == planA.sampling)
    }

    @Test func cacheRootConvenienceInitUsesThatFolder() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let video = try await fixtureVideo()
        let registry = SceneDetectorRegistry()
        registry.register(StubDetector())
        let generator = try MetalMosaicGenerator(sceneCacheRoot: root, detectors: registry)
        _ = try await generator.planMosaic(for: video, config: sceneConfig(), forIphone: false, progressHandler: nil)
        #expect(analysisFiles(in: root).count == 1)
    }

    @Test func defaultRootIsUnchanged() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        #expect(SceneAnalyzer.defaultCacheRoot == caches.appendingPathComponent("MosaicKit/Scenes", isDirectory: true))
        #expect(SceneAnalyzer.defaultCacheRoot.path.hasSuffix("/MosaicKit/Scenes"))
    }
}
