import AVFoundation
import Foundation
import Testing
@testable import MosaicKit

private actor CallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private final class Log<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []
    func add(_ v: Value) { lock.lock(); items.append(v); lock.unlock() }
    var all: [Value] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Returns a fixed list of shots, reporting `steps` as detection progress first.
private struct StubProvider: SceneAnalysisProviding {
    enum Behavior: Sendable { case succeed, fail(SceneDetectionError), waitUntilCancelled }

    var segments: [SceneSegment]
    var duration: Double
    var behavior: Behavior = .succeed
    var steps: [Double] = []
    var progress: @Sendable (Double) -> Void = { _ in }
    var calls = CallCounter()

    func analysis(for source: SceneSource) async throws -> SceneAnalysis {
        await calls.increment()
        for step in steps { progress(step) }
        switch behavior {
        case .fail(let error): throw error
        case .waitUntilCancelled: try await Task.sleep(for: .seconds(60))
        case .succeed: break
        }
        return SceneAnalysis(
            fingerprint: "stub", detector: FixedShotsProvider.identity, capabilities: SceneCapabilities(),
            duration: duration, segments: segments, createdAt: Date(timeIntervalSince1970: 0), detectionSeconds: 0)
    }
}

private func shots(_ bounds: [Double]) -> [SceneSegment] {
    (0..<(bounds.count - 1)).map {
        SceneSegment(kind: .shot, start: bounds[$0], duration: bounds[$0 + 1] - bounds[$0],
                     boundaryBefore: $0 == 0 ? .start : .hardCut)
    }
}

private func fileSource(duration: Double) -> SceneSource {
    SceneSource(url: URL(fileURLWithPath: "/nonexistent/source.mp4"), duration: duration, fps: 24,
                pixelSize: CGSize(width: 640, height: 360))
}

struct PreviewSceneTests {
    // MARK: Pure adapter

    private func plan(_ bounds: [Double], count: Int, minimumShot: Double = 0.75) -> ShotPlan {
        let analysis = SceneAnalysis(
            fingerprint: "f", detector: FixedShotsProvider.identity, capabilities: SceneCapabilities(),
            duration: bounds.last ?? 0, segments: shots(bounds), createdAt: Date(timeIntervalSince1970: 0),
            detectionSeconds: 0)
        return ShotPlanner.plan(analysis: analysis, slotCount: count, minimumShot: minimumShot, inset: PreviewScenePlan.inset)
    }

    @Test func extractCountEqualsLegacyCount() {
        let p = plan([0, 30, 60, 90, 120], count: 10)
        let extracts = PreviewScenePlan.extracts(plan: p, slotDuration: 1.5, count: 10)
        let units = extracts.reduce(0.0) { $0 + $1.duration / 1.5 }
        #expect(abs(units - 10) < 1e-9)
        #expect(extracts.map(\.shotIndex) == extracts.map(\.shotIndex).sorted())
        for e in extracts { #expect(e.start >= 0 && e.start + e.duration <= 120) }
    }

    @Test func contiguousWhenItFitsElseSeparateExtracts() {
        // One shot gets k = 4 samples (cap 0.5 N with 3+ shots): 4 x 1.5 = 6 s > 5 s, so four extracts.
        let p = plan([0, 100, 102, 104], count: 8, minimumShot: 0.75)
        let extracts = PreviewScenePlan.extracts(plan: p, slotDuration: 1.5, count: 8)
        let first = extracts.filter { $0.shotIndex == 0 }
        #expect(first.count > 1)
        #expect(first.allSatisfy { abs($0.duration - 1.5) < 1e-9 })

        let small = PreviewScenePlan.extracts(plan: plan([0, 100, 102, 104], count: 8), slotDuration: 0.5, count: 8)
        // 0.5 s slots: a shot holding 3 samples is one 1.5 s extract.
        #expect(small.contains { $0.duration > 0.5 })
    }

    @Test func noCutKeepsLegacyExtractsExactly() async throws {
        let provider = StubProvider(segments: shots([0, 60]), duration: 60)
        let resolution = try #require(try await PreviewScenePlan.resolve(
            provider: provider, source: fileSource(duration: 60), options: SceneOptions(mode: .on),
            count: 12, slotDuration: 2))
        #expect(resolution.report.outcome == .noCuts)
        #expect(resolution.extracts.isEmpty)
        #expect(resolution.report.shotsTotal == 1)
    }

    @Test func shortShotsBelowThreeQuartersSecondAreNotGivenExtracts() async throws {
        var segments = shots([0, 10])
        segments.append(SceneSegment(kind: .dissolve, start: 10, duration: 0.2, boundaryBefore: .transition))
        segments.append(SceneSegment(kind: .shot, start: 10.2, duration: 0.5, boundaryBefore: .transition))
        segments.append(SceneSegment(kind: .dissolve, start: 10.7, duration: 0.2, boundaryBefore: .transition))
        segments.append(SceneSegment(kind: .shot, start: 10.9, duration: 9.1, boundaryBefore: .transition))
        let provider = StubProvider(segments: segments, duration: 20)
        let resolution = try #require(try await PreviewScenePlan.resolve(
            provider: provider, source: fileSource(duration: 20), options: SceneOptions(mode: .on),
            count: 6, slotDuration: 1))
        #expect(resolution.report.outcome == .applied)
        #expect(resolution.report.shotsTotal == 3)
        #expect(resolution.report.shotsShown == 2)
        #expect(!resolution.extracts.contains { $0.shotIndex == 1 })
    }

    @Test func markersMatchOutputTimeline() {
        let p = plan([0, 30, 60, 90], count: 9)
        let extracts = PreviewScenePlan.extracts(plan: p, slotDuration: 1, count: 9)
        let markers = PreviewScenePlan.markers(extracts: extracts, playbackSpeed: 2)
        let total = extracts.reduce(0.0) { $0 + $1.duration } / 2
        #expect(abs(markers.reduce(0.0) { $0 + $1.outputDuration } - total) < 1e-9)
        var expectedStart = 0.0
        for m in markers {
            #expect(abs(m.outputStart - expectedStart) < 1e-9)
            expectedStart += m.outputDuration
        }
        #expect(markers.map(\.shotIndex) == [0, 1, 2])
        #expect(PreviewScenePlan.markers(extracts: extracts, playbackSpeed: 0).isEmpty)
    }

    @Test func speedUpNeverAddedAndResumableExportStillEligible() {
        var config = PreviewConfiguration(targetDuration: 10, density: .xxl, includeAudio: false)
        config.scenes = SceneOptions(mode: .on)
        let (extractDuration, speed) = config.calculateExtractParameters(forVideoDuration: 87)
        // Scenes change where the extracts are, never the speed: the legacy speed is what is used.
        let off = PreviewConfiguration(targetDuration: 10, density: .xxl, includeAudio: false)
        #expect(off.calculateExtractParameters(forVideoDuration: 87).playbackSpeed == speed)
        #expect(extractDuration > 0)
        #expect(ResumablePreviewExports.isEligible(config: config, playbackSpeed: 1) == off.enableResumableExport
                && config.exportMode == .native)
    }

    @Test func shotPillTextFormat() {
        #expect(PreviewScenePlan.shotPillText(shotIndex: 0, total: 12) == "shot 1/12")
        #expect(PreviewScenePlan.shotPillText(shotIndex: 11, total: 12) == "shot 12/12")
    }

    @Test func detectionProgressUsesTheRealFraction() {
        #expect(PreviewScenePlan.detectionProgress(0) == 0)
        #expect(abs(PreviewScenePlan.detectionProgress(0.5) - 0.025) < 1e-12)
        #expect(PreviewScenePlan.detectionProgress(7) == 0.05)
        #expect(PreviewScenePlan.detectionProgress(.nan) == 0)
    }

    @Test func videoUnderFiveSecondsMatchesLegacyWithoutProviderCall() async throws {
        let provider = StubProvider(segments: shots([0, 2, 4]), duration: 4)
        let resolution = try await PreviewScenePlan.resolve(
            provider: provider, source: fileSource(duration: 4.9), options: SceneOptions(mode: .on),
            count: 6, slotDuration: 1)
        #expect(resolution == nil)
        #expect(await provider.calls.value == 0)
    }

    @Test func scenesOffMakesNoProviderCall() async throws {
        let provider = StubProvider(segments: shots([0, 30, 60]), duration: 60)
        let resolution = try await PreviewScenePlan.resolve(
            provider: provider, source: fileSource(duration: 60), options: .off, count: 6, slotDuration: 1)
        #expect(resolution == nil)
        #expect(await provider.calls.value == 0)
    }

    @Test func minimumShotDurationOptionIsUsed() async throws {
        // Two 2 s shots survive the default 0.75 s but not a 3 s minimum, which leaves one: legacy.
        let provider = StubProvider(segments: shots([0, 2, 4]), duration: 4)
        var options = SceneOptions(mode: .on)
        options.minimumShotDuration = 3
        let resolution = try #require(try await PreviewScenePlan.resolve(
            provider: provider, source: fileSource(duration: 8), options: options, count: 4, slotDuration: 1))
        #expect(resolution.report.outcome == .noCuts)
    }

    // MARK: Audio ramps

    private func audioTrack() -> (AVMutableComposition, AVMutableCompositionTrack) {
        let composition = AVMutableComposition()
        let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        return (composition, track)
    }

    @Test func audioRampsPresentOnlyWhenScenesOn() throws {
        let (composition, track) = audioTrack()
        _ = composition
        let ranges = [
            CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600)),
            CMTimeRange(start: CMTime(seconds: 2, preferredTimescale: 600), duration: CMTime(seconds: 2, preferredTimescale: 600)),
        ]
        #expect(PreviewGenerationLogic.makeAudioMix(track: track, playbackSpeed: 1, rampRanges: nil) == nil)
        #expect(PreviewGenerationLogic.makeAudioMix(track: track, playbackSpeed: 1, rampRanges: Array(ranges.prefix(1))) == nil)

        let mix = try #require(PreviewGenerationLogic.makeAudioMix(track: track, playbackSpeed: 1, rampRanges: ranges))
        let params = try #require(mix.inputParameters.first)
        var start: Float = -1, end: Float = -1
        var range = CMTimeRange.zero
        // Fade out into the join at 2 s, fade in from it; each 30 ms.
        #expect(params.getVolumeRamp(for: CMTime(seconds: 1.985, preferredTimescale: 600),
                                     startVolume: &start, endVolume: &end, timeRange: &range))
        #expect(start == 1 && end == 0)
        #expect(abs(range.duration.seconds - 0.03) < 0.002)
        #expect(params.getVolumeRamp(for: CMTime(seconds: 2.015, preferredTimescale: 600),
                                     startVolume: &start, endVolume: &end, timeRange: &range))
        #expect(start == 0 && end == 1)
    }

    @Test func speedUpStillGetsItsAudioMixWithoutRamps() throws {
        let (composition, track) = audioTrack()
        _ = composition
        let mix = try #require(PreviewGenerationLogic.makeAudioMix(track: track, playbackSpeed: 1.5, rampRanges: nil))
        #expect(mix.inputParameters.first?.audioTimePitchAlgorithm == .timeDomain)
    }

    // MARK: End to end

    private func fixtureVideo() async throws -> VideoInput {
        let url = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
        return try await VideoInput(from: url)
    }

    private func makeConfig(scenes: SceneOptions) throws -> (PreviewConfiguration, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitPreviewScenes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var config = PreviewConfiguration(
            targetDuration: 10, density: .xxl, format: .mp4, includeAudio: false, outputDirectory: dir,
            exportMode: .native, exportPresetName: .AVAssetExportPresetMediumQuality,
            enableAppLifecycleMonitor: false, enableExportRetry: false)
        config.overwrite = true
        config.scenes = scenes
        return (config, dir)
    }

    private func duration(of url: URL) async throws -> Double {
        try await AVURLAsset(url: url).load(.duration).seconds
    }

    @Test func appliedPreviewReportsMarkersStatusesAndProgress() async throws {
        let video = try await fixtureVideo()
        let (config, dir) = try makeConfig(scenes: SceneOptions(mode: .on))
        defer { try? FileManager.default.removeItem(at: dir) }
        let sourceDuration = try await duration(of: video.url)
        let generator = PreviewVideoGenerator { progress in
            StubProvider(segments: shots([0, 29, 58, sourceDuration]), duration: sourceDuration,
                         steps: [0.25, 0.5, 1], progress: progress)
        }
        let log = Log<PreviewGenerationProgress>()
        let outcome = try await generator.generateReportingScenes(for: video, config: config) { log.add($0) }

        let report = try #require(outcome.scenes)
        #expect(report.outcome == .applied)
        #expect(report.shotsTotal == 3)
        #expect(outcome.markers.map(\.shotIndex) == [0, 1, 2])
        #expect(FileManager.default.fileExists(atPath: outcome.url.path))

        let output = try await duration(of: outcome.url)
        let markerTotal = outcome.markers.reduce(0.0) { $0 + $1.outputDuration }
        #expect(abs(output - markerTotal) < 1.0)

        let events = log.all
        #expect(events.first?.status == .detectingScenes)
        let detecting = events.filter { $0.status == .detectingScenes }.map(\.progress)
        #expect(detecting.contains { abs($0 - 0.0125) < 1e-9 })
        #expect(detecting.contains { abs($0 - 0.025) < 1e-9 })
        #expect(detecting.contains { abs($0 - 0.05) < 1e-9 })
        #expect(events.last?.status == .completed)
    }

    @Test func singleShotMatchesScenesOffOutput() async throws {
        let video = try await fixtureVideo()
        let (offConfig, offDir) = try makeConfig(scenes: .off)
        let (onConfig, onDir) = try makeConfig(scenes: SceneOptions(mode: .on))
        defer { try? FileManager.default.removeItem(at: offDir); try? FileManager.default.removeItem(at: onDir) }
        let sourceDuration = try await duration(of: video.url)
        let generator = PreviewVideoGenerator { progress in
            StubProvider(segments: shots([0, sourceDuration]), duration: sourceDuration, progress: progress)
        }
        let off = try await generator.generateReportingScenes(for: video, config: offConfig)
        let on = try await generator.generateReportingScenes(for: video, config: onConfig)
        #expect(off.scenes == nil && off.markers.isEmpty)
        #expect(on.scenes?.outcome == .noCuts)
        #expect(on.markers.isEmpty)
        let offDuration = try await duration(of: off.url)
        let onDuration = try await duration(of: on.url)
        #expect(abs(offDuration - onDuration) < 0.05)
    }

    @Test func detectorFailureThrowsTypedErrorNotLegacyFallback() async throws {
        let video = try await fixtureVideo()
        let (config, dir) = try makeConfig(scenes: SceneOptions(mode: .on))
        defer { try? FileManager.default.removeItem(at: dir) }
        let generator = PreviewVideoGenerator { progress in
            StubProvider(segments: [], duration: 0, behavior: .fail(.modelUnavailable), progress: progress)
        }
        do {
            _ = try await generator.generateReportingScenes(for: video, config: config)
            Issue.record("expected a scene detection error")
        } catch PreviewError.sceneDetectionFailed(let error) {
            #expect(error == .modelUnavailable)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func cancelDuringDetectionReportsCancelled() async throws {
        let video = try await fixtureVideo()
        let (config, dir) = try makeConfig(scenes: SceneOptions(mode: .on))
        defer { try? FileManager.default.removeItem(at: dir) }
        let generator = PreviewVideoGenerator { progress in
            StubProvider(segments: [], duration: 0, behavior: .waitUntilCancelled, progress: progress)
        }
        let task = Task { try await generator.generateReportingScenes(for: video, config: config) }
        try await Task.sleep(for: .milliseconds(500))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("expected cancellation")
        } catch PreviewError.cancelled {
            // expected
        }
    }

    @Test func scenesOffUsesNoProviderAndReportsNothing() async throws {
        let video = try await fixtureVideo()
        let (config, dir) = try makeConfig(scenes: .off)
        defer { try? FileManager.default.removeItem(at: dir) }
        let calls = CallCounter()
        let generator = PreviewVideoGenerator { progress in
            StubProvider(segments: [], duration: 0, progress: progress, calls: calls)
        }
        let log = Log<PreviewGenerationProgress>()
        let outcome = try await generator.generateReportingScenes(for: video, config: config) { log.add($0) }
        #expect(outcome.scenes == nil)
        #expect(await calls.value == 0)
        #expect(!log.all.contains { $0.status == .detectingScenes })
        #expect(log.all.first?.status == .analyzing)
    }
}

// MARK: - Choosing the cache folder on the coordinator

private struct CoordinatorStubDetector: SceneDetector {
    var identity = SceneDetectorIdentity(id: "preview-coordinator-cache-stub", version: "1", algorithmVersion: 1)
    let calls = CallCounter()

    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] {
        await calls.increment()
        return shots([0, 29, 58, source.duration])
    }
}

@Suite("Preview coordinator scene cache folder")
struct PreviewCoordinatorSceneCacheTests {
    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("preview-scene-cache-\(UUID().uuidString)", isDirectory: true)
    }

    private func analysisFiles(in root: URL) -> [URL] {
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "json" }
    }

    private func fixtureVideo() async throws -> VideoInput {
        let url = try #require(Bundle.module.url(forResource: "test_video", withExtension: "mp4"))
        return try await VideoInput(from: url)
    }

    private func makeConfig() throws -> (PreviewConfiguration, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitPreviewCoordCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var config = PreviewConfiguration(
            targetDuration: 10, density: .xxl, format: .mp4, includeAudio: false, outputDirectory: dir,
            exportMode: .native, exportPresetName: .AVAssetExportPresetMediumQuality,
            enableAppLifecycleMonitor: false, enableExportRetry: false)
        config.overwrite = true
        config.scenes = SceneOptions(mode: .on)
        return (config, dir)
    }

    @Test func customCacheReceivesTheAnalysisAndSecondRunIsACacheHit() async throws {
        let root = makeRoot()
        let video = try await fixtureVideo()
        let (config, dir) = try makeConfig()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: dir)
        }
        let detector = CoordinatorStubDetector()
        let registry = SceneDetectorRegistry()
        registry.register(detector)

        let first = PreviewGeneratorCoordinator(concurrencyLimit: 1, sceneCache: DiskSceneCache(root: root), detectors: registry)
        _ = try await first.generatePreview(for: video, config: config)
        #expect(await detector.calls.value == 1)
        #expect(analysisFiles(in: root).count == 1)

        let second = PreviewGeneratorCoordinator(concurrencyLimit: 1, sceneCache: DiskSceneCache(root: root), detectors: registry)
        _ = try await second.generatePreview(for: video, config: config)
        #expect(await detector.calls.value == 1)
    }

    @Test func publicInitsCompileAndDefaultRootIsUnchanged() {
        let root = makeRoot()
        _ = PreviewGeneratorCoordinator(concurrencyLimit: 1, sceneCacheRoot: root)
        _ = PreviewGeneratorCoordinator(concurrencyLimit: 1, sceneCache: DiskSceneCache(root: root))
        _ = PreviewGeneratorCoordinator()
        _ = try? createMosaicCoordinatorWithMetal(concurrencyLimit: 1, sceneCacheRoot: root)
        _ = try? createMosaicCoordinatorWithMetal(concurrencyLimit: 1, sceneCache: DiskSceneCache(root: root))
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        #expect(SceneAnalyzer.defaultCacheRoot == caches.appendingPathComponent("MosaicKit/Scenes", isDirectory: true))
    }
}
