import CryptoKit
import Foundation

/// Stores scene analyses by key. Never throws: a cache that fails is a cache that misses.
public protocol SceneAnalysisCache: Sendable {
    func load(key: String) -> SceneAnalysis?
    func store(_ analysis: SceneAnalysis, key: String)
}

/// Keeps analyses in memory, for tests and for callers that want no disk use.
public final class InMemorySceneCache: SceneAnalysisCache, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: SceneAnalysis] = [:]

    public init() {}

    public func load(key: String) -> SceneAnalysis? {
        lock.lock(); defer { lock.unlock() }
        return entries[key]
    }

    public func store(_ analysis: SceneAnalysis, key: String) {
        lock.lock(); defer { lock.unlock() }
        entries[key] = analysis
    }
}

/// One JSON file per analysis: `<root>/v1/<first two hex of key>/<key>.json`.
public struct DiskSceneCache: SceneAnalysisCache {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// SHA-256 of `fingerprint | detector.id | detector.version | algorithmVersion | schemaVersion`, in hex.
    public static func key(
        fingerprint: String,
        detector: SceneDetectorIdentity,
        schemaVersion: Int = SceneAnalysis.currentSchemaVersion
    ) -> String {
        let text = "\(fingerprint)|\(detector.id)|\(detector.version)|\(detector.algorithmVersion)|\(schemaVersion)"
        return SceneFingerprint.hex(SHA256.hash(data: Data(text.utf8)))
    }

    private var versionDirectory: URL { root.appendingPathComponent("v1", isDirectory: true) }

    private func fileURL(for key: String) -> URL {
        versionDirectory
            .appendingPathComponent(String(key.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(key).json")
    }

    public func load(key: String) -> SceneAnalysis? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let analysis = try? JSONDecoder.sceneCache.decode(SceneAnalysis.self, from: data),
              analysis.schemaVersion == SceneAnalysis.currentSchemaVersion else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return analysis
    }

    public func store(_ analysis: SceneAnalysis, key: String) {
        let url = fileURL(for: key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder.sceneCache.encode(analysis)
            try data.write(to: url, options: .atomic)
        } catch {
            // A failed write leaves no partial file (atomic) and the next run simply misses.
        }
    }

    /// Removes files unused for `maxAgeDays`, then the oldest files until the folder fits in `maxBytes`.
    public func sweep(maxBytes: Int = 200_000_000, maxAgeDays: Int = 365) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: versionDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        ) else { return }

        var files: [(url: URL, size: Int, date: Date)] = []
        for case let url as URL in enumerator {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            files.append((url, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast))
        }

        let cutoff = Date().addingTimeInterval(-Double(maxAgeDays) * 86_400)
        var kept: [(url: URL, size: Int, date: Date)] = []
        for file in files {
            if file.date < cutoff { try? fm.removeItem(at: file.url) } else { kept.append(file) }
        }

        var total = kept.reduce(0) { $0 + $1.size }
        for file in kept.sorted(by: { $0.date < $1.date }) where total > maxBytes {
            try? fm.removeItem(at: file.url)
            total -= file.size
        }
    }
}

private extension JSONEncoder {
    static var sceneCache: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

private extension JSONDecoder {
    static var sceneCache: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
