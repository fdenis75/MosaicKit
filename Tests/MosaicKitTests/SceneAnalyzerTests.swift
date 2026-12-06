import Foundation
import Testing
@testable import MosaicKit

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private struct StubDetector: SceneDetector {
    enum Behavior: Sendable { case succeed, fail(SceneDetectionError), waitUntilCancelled }

    var identity = SceneDetectorIdentity(id: "stub", version: "1", algorithmVersion: 1)
    var behavior: Behavior = .succeed
    var delay: Duration = .zero
    let calls = Counter()
    let started = Counter()

    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] {
        await calls.increment()
        await started.increment()
        progress(0.5)
        progress(0.2) // backwards: must not reach the caller
        switch behavior {
        case .fail(let error):
            throw error
        case .waitUntilCancelled:
            try await Task.sleep(for: .seconds(60))
        case .succeed:
            if delay > .zero { try await Task.sleep(for: delay) }
        }
        progress(0.9)
        return [
            SceneSegment(kind: .shot, start: 0, duration: 4, boundaryBefore: .start),
            SceneSegment(kind: .shot, start: 4, duration: 6, boundaryBefore: .hardCut),
        ]
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
}

struct SceneAnalyzerTests {
    private func makeSource(duration: Double = 10) throws -> SceneSource {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scene-analyzer-\(UUID().uuidString).bin")
        try Data((0..<2048).map { UInt8($0 % 251) }).write(to: url)
        return SceneSource(url: url, duration: duration, fps: 24, pixelSize: CGSize(width: 640, height: 360))
    }

    private func registry(with detector: some SceneDetector) -> SceneDetectorRegistry {
        let r = SceneDetectorRegistry()
        r.register(detector)
        return r
    }

    @Test func cacheHitSkipsDetector() async throws {
        let detector = StubDetector()
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: registry(with: detector))
        let source = try makeSource()
        let first = try await analyzer.analysisResult(for: source)
        let second = try await analyzer.analysisResult(for: source)
        #expect(first.cacheHit == false)
        #expect(second.cacheHit == true)
        #expect(await detector.calls.value == 1)
        #expect(second.analysis == first.analysis)
        #expect(first.analysis.segments.count == 2)
    }

    @Test func singleFlightRunsOneDetectionForConcurrentCalls() async throws {
        var detector = StubDetector()
        detector.delay = .milliseconds(300)
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: registry(with: detector))
        let source = try makeSource()
        let results = try await withThrowingTaskGroup(of: SceneAnalysis.self) { group in
            for _ in 0..<8 { group.addTask { try await analyzer.analysis(for: source) } }
            var out: [SceneAnalysis] = []
            for try await a in group { out.append(a) }
            return out
        }
        #expect(results.count == 8)
        #expect(await detector.calls.value == 1)
    }

    @Test func noDetectorThrowsNoDetectorAvailable() async throws {
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: SceneDetectorRegistry())
        let source = try makeSource()
        await #expect(throws: SceneDetectionError.noDetectorAvailable) {
            _ = try await analyzer.analysis(for: source)
        }
    }

    @Test func detectorErrorPropagatesTyped() async throws {
        var detector = StubDetector()
        detector.behavior = .fail(.decodingFailed)
        let cache = InMemorySceneCache()
        let analyzer = SceneAnalyzer(cache: cache, detectors: registry(with: detector))
        let source = try makeSource()
        await #expect(throws: SceneDetectionError.decodingFailed) {
            _ = try await analyzer.analysis(for: source)
        }
        // Nothing cached, and the next call tries again instead of falling back.
        await #expect(throws: SceneDetectionError.decodingFailed) {
            _ = try await analyzer.analysis(for: source)
        }
        #expect(await detector.calls.value == 2)
    }

    @Test func cancellationThrowsCancellationErrorAndCachesNothing() async throws {
        var detector = StubDetector()
        detector.behavior = .waitUntilCancelled
        let cache = InMemorySceneCache()
        let analyzer = SceneAnalyzer(cache: cache, detectors: registry(with: detector))
        let source = try makeSource()
        let task = Task { try await analyzer.analysis(for: source) }
        while await detector.started.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }

        let key = DiskSceneCache.key(
            fingerprint: try SceneFingerprint.make(url: source.url, trackDuration: source.duration),
            detector: detector.identity)
        #expect(cache.load(key: key) == nil)
    }

    @Test func progressIsMonotonicAndEndsAtOne() async throws {
        let log = ProgressLog()
        let analyzer = SceneAnalyzer(
            cache: InMemorySceneCache(), detectors: registry(with: StubDetector())) { log.add($0) }
        _ = try await analyzer.analysis(for: try makeSource())
        let values = log.all
        #expect(!values.isEmpty)
        #expect(values == values.sorted())
        #expect(values.last == 1)
        #expect(values.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    @Test func sourceShorterThanFiveSecondsReturnsSingleShotWithoutDetecting() async throws {
        let detector = StubDetector()
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: registry(with: detector))
        let analysis = try await analyzer.analysis(for: try makeSource(duration: 4.2))
        #expect(analysis.segments.count == 1)
        #expect(analysis.segments[0].start == 0)
        #expect(analysis.segments[0].duration == 4.2)
        #expect(await detector.calls.value == 0)

        // Short sources need no detector at all.
        let bare = SceneAnalyzer(cache: InMemorySceneCache(), detectors: SceneDetectorRegistry())
        #expect(try await bare.analysis(for: try makeSource(duration: 1)).segments.count == 1)
    }

    @Test func fixedShotsProviderReturnsGivenSegments() async throws {
        let segments = [
            SceneSegment(kind: .shot, start: 0, duration: 3, boundaryBefore: .start),
            SceneSegment(kind: .shot, start: 3, duration: 7, boundaryBefore: .hardCut),
        ]
        let provider = FixedShotsProvider(segments: segments, duration: 10)
        let analysis = try await provider.analysis(for: try makeSource())
        #expect(analysis.segments == segments)
        #expect(analysis.duration == 10)
    }

    @Test func registryPrefersReadyModelOverClassical() {
        struct Model: SceneDetector {
            var identity = SceneDetectorIdentity(id: "model", version: "1", algorithmVersion: 1)
            var isModelBased: Bool { true }
            var ready: Bool
            var isReady: Bool { ready }
            func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] { [] }
        }
        let r = SceneDetectorRegistry()
        r.register(StubDetector())
        r.register(Model(ready: false))
        #expect(r.preferred()?.identity.id == "stub")
        r.register(Model(ready: true))
        #expect(r.preferred()?.identity.id == "model")
    }
}
