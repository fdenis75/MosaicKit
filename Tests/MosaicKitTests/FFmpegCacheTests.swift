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
}
