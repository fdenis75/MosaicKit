import Foundation
import Testing
@testable import MosaicKit

struct SceneAnalyzerSweepTests {
    @Test func analyzerInitSweepsAStaleDiskCache() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("scene-sweep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        let detector = SceneDetectorIdentity(id: "stub", version: "1", algorithmVersion: 1)
        let key = DiskSceneCache.key(fingerprint: "old", detector: detector)
        cache.store(SceneAnalysis(
            fingerprint: "old", detector: detector, capabilities: SceneCapabilities(), duration: 10,
            segments: [], createdAt: Date(), detectionSeconds: 0), key: key)
        let file = root.appendingPathComponent("v1/\(key.prefix(2))/\(key).json")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-400 * 86_400)], ofItemAtPath: file.path)

        _ = SceneAnalyzer(cache: cache, detectors: SceneDetectorRegistry())

        for _ in 0..<100 where FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
