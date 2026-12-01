import CryptoKit
import Foundation
import ObjectiveC
import OSLog
import Synchronization

private let logger = Logger(subsystem: "com.mosaicKit", category: "ffmpeg-cache")

/// The folder of intermediate files (remuxes, seekable copies, player extracts), evicted least
/// recently used first.
enum FFmpegCache {
    /// A file unused for this long is deleted.
    static let maximumAge: TimeInterval = 48 * 60 * 60

    /// What this process is reading and writing, by ``stateKey(_:)``. Deletions happen under the
    /// same lock, so a file can't be leased or reserved around between the check and the removal.
    private struct State {
        /// How many readers hold each file. Eviction and expiry leave held files alone.
        var held: [String: Int] = [:]
        /// The bytes each partial file being written is expected to take.
        var reserved: [String: Int64] = [:]
    }
    private static let state = Mutex(State())

    /// The resolved folder plus the file name: the same before and after the file exists.
    private static func stateKey(_ file: URL) -> String {
        file.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(file.lastPathComponent).path
    }

    /// Keeps a file from deletion for as long as the lease is alive (this process only). The file
    /// need not exist yet. With `maximumBytes`, releasing the file's last lease trims its folder.
    final class Lease: Sendable {
        private let file: URL
        private let key: String
        private let maximumBytes: Int64?

        init(_ file: URL, trimmingTo maximumBytes: Int64? = nil) {
            let key = FFmpegCache.stateKey(file)
            self.file = file
            self.key = key
            self.maximumBytes = maximumBytes
            FFmpegCache.state.withLock { $0.held[key, default: 0] += 1 }
        }

        deinit {
            let key = self.key
            let released = FFmpegCache.state.withLock { state -> Bool in
                state.held[key, default: 1] -= 1
                guard state.held[key] == 0 else { return false }
                state.held[key] = nil
                return true
            }
            if released, let maximumBytes {
                FFmpegCache.trim(file.deletingLastPathComponent(), maximumBytes: maximumBytes)
            }
        }
    }

    /// Room set aside for a partial file until ``end()``.
    final class Reservation: Sendable {
        private let key: String

        fileprivate init(key: String) {
            self.key = key
        }

        /// Gives the room back. Safe to call more than once.
        func end() {
            let key = self.key
            FFmpegCache.state.withLock { $0.reserved[key] = nil }
        }

        deinit { end() }
    }

    /// Makes room for `bytes` and counts them against the limit until the reservation ends, so
    /// jobs writing at the same time see each other. Never waits: an oversized file empties what
    /// it can and is written anyway.
    static func reserve(_ partial: URL, bytes: Int64, maximumBytes: Int64) -> Reservation {
        let directory = partial.deletingLastPathComponent()
        let key = stateKey(partial)
        expire(directory)
        state.withLock {
            evict(&$0, in: directory, toFit: bytes, maximumBytes: maximumBytes)
            $0.reserved[key] = bytes
        }
        return Reservation(key: key)
    }

    /// Keeps `lease` for as long as `owner` (the asset or composition reading the file) is alive.
    static func hold(_ lease: Lease, for owner: AnyObject) {
        // Each lease is its own key, so one owner can hold several files.
        objc_setAssociatedObject(owner, Unmanaged.passUnretained(lease).toOpaque(), lease, .OBJC_ASSOCIATION_RETAIN)
    }

    /// Keeps `source`, and the leases it holds, alive as long as `owner`. For a composition or
    /// player item built from `source`: it reads the same files by URL without retaining it.
    static func keep(_ source: AnyObject, aliveWith owner: AnyObject) {
        objc_setAssociatedObject(owner, Unmanaged.passUnretained(source).toOpaque(), source, .OBJC_ASSOCIATION_RETAIN)
    }

    static func isHeld(_ file: URL) -> Bool {
        let key = stateKey(file)
        return state.withLock { $0.held[key] != nil }
    }

    /// The cache file of `source`: the first 16 hex digits of the SHA-256 of its URL (plus, for a
    /// local file, its size and modification date, so a file rewritten in place is redone) and
    /// of `variant`, which names how the file was made.
    static func file(for source: URL, variant: String, extension pathExtension: String, in directory: URL) -> URL {
        let digest = SHA256.hash(data: Data("\(key(for: source))#\(variant)".utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(name).\(pathExtension)")
    }

    /// Identifies a source and its current contents.
    static func key(for source: URL) -> String {
        var key = source.absoluteString
        if source.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: source.path) {
            let size = (attributes[.size] as? Int64) ?? 0
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            key += "#\(size)#\(modified)"
        }
        return key
    }

    /// `file` if it exists, marked as just used.
    static func existing(_ file: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return file
    }

    /// A partial file for one job to write before ``publish(_:as:)``. Unique per call, so two
    /// jobs making the same file never write or delete each other's.
    static func partial(of destination: URL) -> URL {
        destination.deletingPathExtension()
            .appendingPathExtension(UUID().uuidString)
            .appendingPathExtension("part")
            .appendingPathExtension(destination.pathExtension)
    }

    /// Renames `partial` to `destination`. Another job having made it first is success.
    static func publish(_ partial: URL, as destination: URL) throws {
        do {
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            guard FileManager.default.fileExists(atPath: destination.path) else { throw error }
        }
    }

    private static let extensions: Set<String> = ["mp4", "mkv"]

    private static func isCacheName(_ stem: some StringProtocol) -> Bool {
        stem.count == 16 && stem.allSatisfy(\.isHexDigit)
    }

    /// Whether `url` has a name this cache gives: nothing else in the folder is ever deleted.
    private static func isCacheFile(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension) && isCacheName(url.deletingPathExtension().lastPathComponent)
    }

    /// Whether `url` is named as ``partial(of:)`` names a file being written.
    private static func isPartialFile(_ url: URL) -> Bool {
        let parts = url.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && isCacheName(parts[0]) && UUID(uuidString: String(parts[1])) != nil
            && parts[2] == "part" && extensions.contains(String(parts[3]))
    }

    private typealias Entry = (url: URL, size: Int64, used: Date)

    private static func entries(in directory: URL, where include: (URL) -> Bool) throws -> [Entry] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let contents = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        return contents.filter(include).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }

    /// The finished files in `directory`, oldest use first. Files being written are left out.
    static func files(in directory: URL) throws -> [(url: URL, size: Int64, used: Date)] {
        try entries(in: directory, where: isCacheFile).sorted { $0.used < $1.used }
    }

    static func clear(_ directory: URL) throws {
        for file in try files(in: directory) {
            try FileManager.default.removeItem(at: file.url)
        }
    }

    /// Deletes the files, finished or partial, unused for ``maximumAge``. Files being read or
    /// written are kept.
    static func expire(_ directory: URL, now: Date = Date()) {
        state.withLock { state in
            guard let found = try? entries(in: directory, where: { isCacheFile($0) || isPartialFile($0) }) else { return }
            for entry in found where now.timeIntervalSince(entry.used) > maximumAge {
                let key = stateKey(entry.url)
                guard state.held[key] == nil, state.reserved[key] == nil else { continue }
                try? FileManager.default.removeItem(at: entry.url)
                logger.info("Expired \(entry.url.lastPathComponent, privacy: .public) from the ffmpeg cache")
            }
        }
    }

    /// Expires old files, then evicts down to `maximumBytes`.
    static func trim(_ directory: URL, maximumBytes: Int64, now: Date = Date()) {
        expire(directory, now: now)
        evict(in: directory, toFit: 0, maximumBytes: maximumBytes)
    }

    /// Deletes the least recently used files until `incoming` more bytes fit in `maximumBytes`.
    /// Partial files and reservations count but are never deleted here. Files being read are
    /// skipped, so the cache can stay over its limit while they are.
    static func evict(in directory: URL, toFit incoming: Int64, maximumBytes: Int64) {
        state.withLock { evict(&$0, in: directory, toFit: incoming, maximumBytes: maximumBytes) }
    }

    private static func evict(_ state: inout State, in directory: URL, toFit incoming: Int64, maximumBytes: Int64) {
        guard var files = try? files(in: directory) else { return }
        var partials: [String: Int64] = [:]
        for entry in (try? entries(in: directory, where: isPartialFile)) ?? [] {
            partials[stateKey(entry.url)] = entry.size
        }
        // A reserved partial counts once, at the larger of its size and its reservation.
        let folder = directory.resolvingSymlinksInPath().path
        for (key, bytes) in state.reserved where (key as NSString).deletingLastPathComponent == folder {
            partials[key] = max(bytes, partials[key] ?? 0)
        }
        var total = files.reduce(0) { $0 + $1.size } + partials.values.reduce(0, +)
        while total + incoming > maximumBytes, !files.isEmpty {
            let oldest = files.removeFirst()
            if state.held[stateKey(oldest.url)] != nil { continue }
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
            logger.info("Evicted \(oldest.url.lastPathComponent, privacy: .public) from the ffmpeg cache")
        }
    }
}
