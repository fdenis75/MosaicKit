import Foundation
import Testing
@testable import MosaicKit

private actor CallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private struct CountingDetector: SceneDetector {
    var identity = SceneDetectorIdentity(id: "sidecar-stub", version: "1", algorithmVersion: 1)
    let calls = CallCounter()

    func detect(_ source: SceneSource, progress: @Sendable (Double) -> Void) async throws -> [SceneSegment] {
        await calls.increment()
        return [
            SceneSegment(kind: .shot, start: 0, duration: 4, boundaryBefore: .start),
            SceneSegment(kind: .shot, start: 4, duration: 6, boundaryBefore: .hardCut),
        ]
    }
}

struct SceneSidecarTests {
    private static let detector = SceneDetectorIdentity(id: "d", version: "1", algorithmVersion: 1)

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("scene-sidecar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func makeSource() throws -> SceneSource {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scene-sidecar-\(UUID().uuidString).bin")
        try Data((0..<2048).map { UInt8($0 % 251) }).write(to: url)
        return SceneSource(url: url, duration: 10, fps: 24, pixelSize: CGSize(width: 640, height: 360))
    }

    private func makeSidecar() -> SceneSidecar {
        SceneSidecar(
            fingerprint: "abc",
            detector: Self.detector,
            report: SceneReport(outcome: .applied, detector: Self.detector, shotsTotal: 2, shotsShown: 2, cacheHit: true),
            markers: [PreviewSceneMarker(shotIndex: 0, outputStart: 0, outputDuration: 2, sourceStart: 0, sourceDuration: 4)],
            cellShotIndexes: [0, 0, 1])
    }

    @Test func sidecarRoundTrips() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clip.jpg")
        let sidecar = makeSidecar()
        try SceneSidecarStore.write(sidecar, forOutput: output)
        #expect(SceneSidecarStore.read(forOutput: output) == sidecar)
    }

    @Test func sidecarSitsNextToOutputWithScenesJsonSuffix() throws {
        let output = URL(fileURLWithPath: "/tmp/some folder/clip.mp4")
        let url = SceneSidecarStore.url(forOutput: output)
        #expect(url.deletingLastPathComponent() == output.deletingLastPathComponent())
        #expect(url.lastPathComponent == "clip.mp4.scenes.json")
    }

    @Test func missingOrCorruptSidecarReadsNil() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clip.jpg")
        #expect(SceneSidecarStore.read(forOutput: output) == nil)
        try Data("not json".utf8).write(to: SceneSidecarStore.url(forOutput: output))
        #expect(SceneSidecarStore.read(forOutput: output) == nil)
    }

    @Test func sidecarNotWrittenWhenScenesOff() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clip.jpg")
        let sidecar = makeSidecar()
        SceneSidecarStore.record(options: SceneOptions(mode: .off, writeSidecar: true), forOutput: output, sidecar: sidecar)
        #expect(!FileManager.default.fileExists(atPath: SceneSidecarStore.url(forOutput: output).path))
    }

    @Test func sidecarNotWrittenWhenOptionDisabled() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clip.jpg")
        let sidecar = makeSidecar()
        SceneSidecarStore.record(options: SceneOptions(mode: .on, writeSidecar: false), forOutput: output, sidecar: sidecar)
        #expect(!FileManager.default.fileExists(atPath: SceneSidecarStore.url(forOutput: output).path))
        SceneSidecarStore.record(options: SceneOptions(mode: .on, writeSidecar: true), forOutput: output, sidecar: sidecar)
        #expect(SceneSidecarStore.read(forOutput: output) == sidecar)
    }

    @Test func writeFailureIsLoggedNotThrown() {
        let output = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/clip.jpg")
        SceneSidecarStore.record(options: SceneOptions(mode: .on), forOutput: output, sidecar: makeSidecar())
        #expect(SceneSidecarStore.read(forOutput: output) == nil)
    }

    @Test func deletingSidecarDoesNotTriggerRescan() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clip.jpg")
        let detector = CountingDetector()
        let registry = SceneDetectorRegistry()
        registry.register(detector)
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: registry)
        let source = try makeSource()
        let first = try await analyzer.analysisResult(for: source)
        try SceneSidecarStore.write(makeSidecar(), forOutput: output)
        try FileManager.default.removeItem(at: SceneSidecarStore.url(forOutput: output))
        let second = try await analyzer.analysisResult(for: source)
        #expect(second.cacheHit)
        #expect(second.analysis == first.analysis)
        #expect(await detector.calls.value == 1)
    }

    @Test func cachedAnalysisNeverCallsDetector() async throws {
        let detector = CountingDetector()
        let registry = SceneDetectorRegistry()
        registry.register(detector)
        let analyzer = SceneAnalyzer(cache: InMemorySceneCache(), detectors: registry)
        let source = try makeSource()
        #expect(await analyzer.cachedAnalysis(for: source) == nil)
        #expect(await detector.calls.value == 0)
        let scanned = try await analyzer.analysis(for: source)
        #expect(await analyzer.cachedAnalysis(for: source) == scanned)
        #expect(await detector.calls.value == 1)
        // No detector registered, short source: still nil, never throws.
        let bare = SceneAnalyzer(cache: InMemorySceneCache(), detectors: SceneDetectorRegistry())
        #expect(await bare.cachedAnalysis(for: source) == nil)
        var short = source
        short.duration = 2
        #expect(await analyzer.cachedAnalysis(for: short) == nil)
    }

    @Test func writeSidecarExcludedFromNamesAndHash() {
        var on = MosaicConfiguration.default
        on.scenes = SceneOptions(mode: .on, writeSidecar: true)
        var noSidecar = on
        noSidecar.scenes.writeSidecar = false
        #expect(on.configurationHash == noSidecar.configurationHash)
        #expect(on.scenes.nameToken == noSidecar.scenes.nameToken)
        var withMinimum = SceneOptions(mode: .on, minimumShotDuration: 1.5, writeSidecar: true)
        let token = withMinimum.nameToken
        withMinimum.writeSidecar = false
        #expect(withMinimum.nameToken == token)
    }
}
