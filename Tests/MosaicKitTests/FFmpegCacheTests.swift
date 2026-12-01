import AVFoundation
import Foundation
import Testing
@testable import MosaicKit

@Suite("ffmpeg cache")
struct FFmpegCacheTests {
    static let old = Date(timeIntervalSinceNow: -49 * 60 * 60)
    static let part = "000000000000000c.\(UUID().uuidString).part.mp4"

    static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @discardableResult
    static func write(_ name: String, in folder: URL, bytes: Int = 100, date: Date = Date()) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(count: bytes).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        return file
    }

    static func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test("Files unused for 48 hours are deleted, held and foreign files are not")
    func expiry() throws {
        try Self.withFolder { folder in
            try Self.write("000000000000000a.mp4", in: folder, date: Self.old)
            let held = try Self.write("000000000000000b.mkv", in: folder, date: Self.old)
            try Self.write("000000000000000d.mp4", in: folder)
            try Self.write("holiday.mp4", in: folder, date: Self.old)
            let lease = FFmpegCache.Lease(held)
            FFmpegCache.expire(folder)
            #expect(try Self.names(folder) == ["000000000000000b.mkv", "000000000000000d.mp4", "holiday.mp4"])
            withExtendedLifetime(lease) {}
        }
    }

    @Test("A partial file is deleted only once it is 48 hours old")
    func leftovers() throws {
        try Self.withFolder { folder in
            let stale = "000000000000000e.\(UUID().uuidString).part.mkv"
            try Self.write(stale, in: folder, date: Self.old)
            try Self.write(Self.part, in: folder)
            FFmpegCache.expire(folder)
            #expect(try Self.names(folder) == [Self.part])
        }
    }

    @Test("Another run's partial file counts toward the limit")
    func strayPartialCounts() throws {
        try Self.withFolder { folder in
            try Self.write("000000000000000a.mp4", in: folder)
            try Self.write(Self.part, in: folder)
            FFmpegCache.trim(folder, maximumBytes: 150)
            #expect(try Self.names(folder) == [Self.part])
        }
    }

    static func threeFiles(in folder: URL) throws {
        for (age, name) in [(30, "0000000000000001.mp4"), (20, "0000000000000002.mp4"), (10, "0000000000000003.mp4")] {
            try write(name, in: folder, date: Date(timeIntervalSinceNow: -Double(age)))
        }
    }

    static func partial(_ name: String, in folder: URL) -> URL {
        FFmpegCache.partial(of: folder.appendingPathComponent(name))
    }

    @Test("Parallel jobs see each other's reservations")
    func reservations() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let first = FFmpegCache.reserve(Self.partial("00000000000000f1.mp4", in: folder), bytes: 100, maximumBytes: 300)
            let second = FFmpegCache.reserve(Self.partial("00000000000000f2.mp4", in: folder), bytes: 100, maximumBytes: 300)
            #expect(try Self.names(folder) == ["0000000000000003.mp4"])
            first.end()
            second.end()
        }
    }

    @Test("A reserved partial is counted once, at the larger of its size and its reservation")
    func countedOnce() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let partial = Self.partial("00000000000000f1.mp4", in: folder)
            let reservation = FFmpegCache.reserve(partial, bytes: 0, maximumBytes: 400)
            try Data(count: 200).write(to: partial)
            FFmpegCache.trim(folder, maximumBytes: 400)
            #expect(try Self.names(folder).filter { !$0.contains(".part.") }
                == ["0000000000000002.mp4", "0000000000000003.mp4"])
            reservation.end()
        }
    }

    @Test("A file larger than the limit still gets reserved")
    func oversized() throws {
        try Self.withFolder { folder in
            try Self.threeFiles(in: folder)
            let reservation = FFmpegCache.reserve(Self.partial("00000000000000f1.mp4", in: folder),
                                                  bytes: 1_000, maximumBytes: 300)
            #expect(try Self.names(folder).isEmpty)
            reservation.end()
        }
    }

    @Test("Releasing the last lease trims the folder")
    func trimOnRelease() throws {
        try Self.withFolder { folder in
            let file = try Self.write("000000000000000a.mp4", in: folder, bytes: 200)
            var first: FFmpegCache.Lease? = FFmpegCache.Lease(file, trimmingTo: 100)
            var second: FFmpegCache.Lease? = FFmpegCache.Lease(file, trimmingTo: 100)
            first = nil
            #expect(try Self.names(folder) == ["000000000000000a.mp4"])
            second = nil
            #expect(try Self.names(folder).isEmpty)
            _ = (first, second)
        }
    }

    @Test("A lease taken before the file exists protects it once written")
    func leaseBeforeWrite() throws {
        try Self.withFolder { folder in
            let lease = FFmpegCache.Lease(folder.appendingPathComponent("000000000000000a.mp4"))
            try Self.write("000000000000000a.mp4", in: folder)
            FFmpegCache.trim(folder, maximumBytes: 0)
            #expect(try Self.names(folder) == ["000000000000000a.mp4"])
            withExtendedLifetime(lease) {}
        }
    }
}

#if os(macOS)
extension FFmpegCacheTests {
    @Test("An extract's size is estimated from its bitrates and duration")
    func extractEstimate() {
        #expect(FFmpegExtracts.estimatedBytes(videoBitrate: 7_808_000, duration: 2) == 2_000_000)
    }
}

/// Part of the serialized suite that owns the process-wide ``FFmpegFallback`` switch.
extension TransportStreamSourceTests {
    @Test("Enabling expires old files and leaves the size limit alone")
    func enableOnlyExpires() throws {
        try FFmpegCacheTests.withFolder { folder in
            try FFmpegCacheTests.write("000000000000000a.mp4", in: folder, date: FFmpegCacheTests.old)
            try FFmpegCacheTests.write("000000000000000b.mp4", in: folder)
            // Any executable passes validation; nothing is run.
            try FFmpegFallback.enable(ffmpegBinaryPath: "/bin/ls", ffprobeBinaryPath: "/bin/ls",
                                      cacheDirectory: folder, maximumCacheBytes: 1)
            defer { FFmpegFallback.disable() }
            #expect(try FFmpegCacheTests.names(folder) == ["000000000000000b.mp4"])
        }
    }

    @Test("A copy over the limit stays while it is read, then goes",
          .enabled(if: ffmpegPath != nil, "needs an ffmpeg binary"))
    func copyKeptOnlyWhileRead() async throws {
        let ffmpeg = try #require(Self.ffmpegPath)
        let source = try Self.fixture("hevc_stream")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MosaicKitCache-\(UUID().uuidString)", isDirectory: true)
        try FFmpegFallback.enable(ffmpegBinaryPath: ffmpeg, cacheDirectory: folder, maximumCacheBytes: 1)
        defer {
            FFmpegFallback.disable()
            try? FileManager.default.removeItem(at: folder)
        }
        var asset: AVURLAsset? = try await RemoteVideoSupport.makeAsset(url: source)
        #expect(try Self.cachedMP4s(folder).count == 1)
        #expect(asset != nil)
        asset = nil
        for _ in 0..<100 where try !Self.cachedMP4s(folder).isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try Self.cachedMP4s(folder).isEmpty)
    }
}
#endif
