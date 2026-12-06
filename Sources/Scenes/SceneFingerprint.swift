import CryptoKit
import Foundation

/// A path-free identity for a video file: size, modification time, track duration and a hash of its first and last 64 KiB.
/// A moved or renamed file keeps its fingerprint; an edited file does not.
public enum SceneFingerprint {
    static let sampleBytes = 64 * 1024

    public static func make(url: URL, trackDuration: Double) throws -> String {
        // FileManager, not URL resource values: those are cached on the URL and go stale after an edit.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let mtimeMs = Int64((((attributes[.modificationDate] as? Date) ?? .distantPast).timeIntervalSince1970 * 1000).rounded())
        let durationMs = Int64((trackDuration * 1000).rounded())

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sampler = SHA256()
        try handle.seek(toOffset: 0)
        sampler.update(data: try handle.read(upToCount: sampleBytes) ?? Data())
        try handle.seek(toOffset: UInt64(max(0, size - sampleBytes)))
        sampler.update(data: try handle.read(upToCount: sampleBytes) ?? Data())
        let sampleHash = hex(sampler.finalize())

        let identity = "\(size)|\(mtimeMs)|\(durationMs)|\(sampleHash)"
        return hex(SHA256.hash(data: Data(identity.utf8)))
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
