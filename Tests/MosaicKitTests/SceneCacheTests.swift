import Foundation
import Testing
@testable import MosaicKit

struct SceneCacheTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SceneCacheTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSource(in dir: URL, name: String = "a.bin", size: Int = 300_000) throws -> URL {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in 0..<size { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func patch(_ url: URL, at offset: UInt64, byte: UInt8) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let old = try handle.read(upToCount: 1) ?? Data([0])
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data([old.first.map { $0 &+ byte } ?? byte]))
    }

    private let detector = SceneDetectorIdentity(id: "test", version: "1", algorithmVersion: 1)

    private func analysis(fingerprint: String = "fp", schemaVersion: Int = SceneAnalysis.currentSchemaVersion) -> SceneAnalysis {
        SceneAnalysis(
            schemaVersion: schemaVersion, fingerprint: fingerprint, detector: detector,
            capabilities: SceneCapabilities(), duration: 12.3456,
            segments: [SceneSegment(kind: .shot, start: 0, duration: 12.3456, boundaryBefore: .start)],
            createdAt: Date(timeIntervalSince1970: 1_000_000), detectionSeconds: 1.5)
    }

    @Test func fingerprintSurvivesMove() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeSource(in: dir)
        let sub = dir.appendingPathComponent("moved"); try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let b = sub.appendingPathComponent("renamed.bin")
        try FileManager.default.copyItem(at: a, to: b)
        let mtime = try a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: b.path)
        #expect(try SceneFingerprint.make(url: a, trackDuration: 10) == SceneFingerprint.make(url: b, trackDuration: 10))
    }

    @Test func fingerprintChangesOnEditInFirstOrLast64KiB() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try makeSource(in: dir)
        let mtime = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        let base = try SceneFingerprint.make(url: url, trackDuration: 10)
        try patch(url, at: 100, byte: 1)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        let first = try SceneFingerprint.make(url: url, trackDuration: 10)
        #expect(first != base)
        try patch(url, at: 299_900, byte: 1)
        try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        #expect(try SceneFingerprint.make(url: url, trackDuration: 10) != first)
    }

    @Test func fingerprintChangesOnMtime() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = try makeSource(in: dir)
        let base = try SceneFingerprint.make(url: url, trackDuration: 10)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)], ofItemAtPath: url.path)
        #expect(try SceneFingerprint.make(url: url, trackDuration: 10) != base)
        #expect(try SceneFingerprint.make(url: url, trackDuration: 11) != SceneFingerprint.make(url: url, trackDuration: 10))
    }

    @Test func keyChangesWithDetectorVersionAlgorithmAndSchema() {
        let base = DiskSceneCache.key(fingerprint: "fp", detector: detector)
        #expect(DiskSceneCache.key(fingerprint: "fp", detector: detector) == base)
        #expect(DiskSceneCache.key(fingerprint: "fp2", detector: detector) != base)
        #expect(DiskSceneCache.key(fingerprint: "fp", detector: SceneDetectorIdentity(id: "other", version: "1", algorithmVersion: 1)) != base)
        #expect(DiskSceneCache.key(fingerprint: "fp", detector: SceneDetectorIdentity(id: "test", version: "2", algorithmVersion: 1)) != base)
        #expect(DiskSceneCache.key(fingerprint: "fp", detector: SceneDetectorIdentity(id: "test", version: "1", algorithmVersion: 2)) != base)
        #expect(DiskSceneCache.key(fingerprint: "fp", detector: detector, schemaVersion: SceneAnalysis.currentSchemaVersion + 1) != base)
    }

    @Test func storeThenLoadRoundTrips() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        let key = DiskSceneCache.key(fingerprint: "fp", detector: detector)
        let a = analysis()
        cache.store(a, key: key)
        let file = root.appendingPathComponent("v1/\(key.prefix(2))/\(key).json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(cache.load(key: key) == a)
        #expect(cache.load(key: "missing") == nil)
        #expect(a.duration == 12.346)
    }

    @Test func corruptFileIsDiscardedAndReturnsNil() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        let key = DiskSceneCache.key(fingerprint: "fp", detector: detector)
        cache.store(analysis(), key: key)
        let file = root.appendingPathComponent("v1/\(key.prefix(2))/\(key).json")
        try Data("not json".utf8).write(to: file)
        #expect(cache.load(key: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func oldSchemaFileIsDiscarded() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        let key = DiskSceneCache.key(fingerprint: "fp", detector: detector)
        cache.store(analysis(schemaVersion: SceneAnalysis.currentSchemaVersion - 1), key: key)
        let file = root.appendingPathComponent("v1/\(key.prefix(2))/\(key).json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(cache.load(key: key) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func sweepRemovesOldestOverSizeLimit() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        var keys: [String] = []
        for i in 0..<4 {
            let key = DiskSceneCache.key(fingerprint: "fp\(i)", detector: detector)
            keys.append(key)
            cache.store(analysis(fingerprint: "fp\(i)"), key: key)
            let file = root.appendingPathComponent("v1/\(key.prefix(2))/\(key).json")
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(i - 10) * 60)], ofItemAtPath: file.path)
        }
        let file0 = root.appendingPathComponent("v1/\(keys[0].prefix(2))/\(keys[0]).json")
        let size = try #require(try FileManager.default.attributesOfItem(atPath: file0.path)[.size] as? Int)
        cache.sweep(maxBytes: size * 2 + size / 2)
        #expect(cache.load(key: keys[0]) == nil)
        #expect(cache.load(key: keys[1]) == nil)
        #expect(cache.load(key: keys[2]) != nil)
        #expect(cache.load(key: keys[3]) != nil)
    }

    @Test func sweepRemovesFilesOlderThanMaxAge() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let cache = DiskSceneCache(root: root)
        let old = DiskSceneCache.key(fingerprint: "old", detector: detector)
        let fresh = DiskSceneCache.key(fingerprint: "fresh", detector: detector)
        cache.store(analysis(fingerprint: "old"), key: old)
        cache.store(analysis(fingerprint: "fresh"), key: fresh)
        let oldFile = root.appendingPathComponent("v1/\(old.prefix(2))/\(old).json")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-400 * 86_400)], ofItemAtPath: oldFile.path)
        cache.sweep()
        #expect(cache.load(key: old) == nil)
        #expect(cache.load(key: fresh) != nil)
    }

    @Test func storeIsAtomicNoPartialFileOnFailure() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        // A regular file where the cache root should be: the directory cannot be created.
        let blocker = dir.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let cache = DiskSceneCache(root: blocker.appendingPathComponent("cache"))
        let key = DiskSceneCache.key(fingerprint: "fp", detector: detector)
        cache.store(analysis(), key: key)
        #expect(cache.load(key: key) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["blocker"])

        // On success no temporary file is left behind.
        let root = dir.appendingPathComponent("ok")
        let ok = DiskSceneCache(root: root)
        ok.store(analysis(), key: key)
        let shard = root.appendingPathComponent("v1/\(key.prefix(2))")
        #expect(try FileManager.default.contentsOfDirectory(atPath: shard.path) == ["\(key).json"])
    }

    @Test func inMemoryCacheRoundTrips() {
        let cache = InMemorySceneCache()
        #expect(cache.load(key: "k") == nil)
        cache.store(analysis(), key: "k")
        #expect(cache.load(key: "k") == analysis())
    }
}
